import AppKit
import Foundation

/// Which addresses an agent may fetch or open. An agent reads pages nobody has vetted, and a
/// page can try to send it somewhere it should not go: the Mac itself, or a device on the
/// local network.
enum AgentURLPolicy {
  /// Whether `url` is an http(s) address on the public internet, judged from its text.
  static func isPublicWebURL(_ url: URL) -> Bool {
    guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
      url.user == nil, url.password == nil,
      let host = url.host?.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".")),
      !host.isEmpty
    else { return false }

    // An address in brackets or with a colon is an IPv6 literal. None are needed for the
    // public web, so none are allowed.
    if host.contains(":") || host.hasPrefix("[") { return false }

    let labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
    guard labels.count >= 2, let last = labels.last, !labels.contains("") else { return false }

    // A numeric last label means an address written as numbers, in one of several notations
    // (127.1, 0x7f.0.0.1). Only plain public dotted-decimal ones pass.
    if last.allSatisfy(\.isNumber) || last.hasPrefix("0x") {
      let octets = labels.compactMap { label -> UInt8? in
        label.allSatisfy(\.isNumber) && !(label.count > 1 && label.hasPrefix("0"))
          ? UInt8(label) : nil
      }
      return labels.count == 4 && octets.count == 4 && isPublicIPv4(octets)
    }

    let privateSuffixes = ["localhost", "local", "internal", "lan", "home", "intranet", "arpa"]
    return !privateSuffixes.contains(last)
  }

  /// Whether an agent may hand `url` to the system to open: a public web page, or an email
  /// for the user to look over and send themselves.
  static func isOpenable(_ url: URL) -> Bool {
    url.scheme?.lowercased() == "mailto" || isPublicWebURL(url)
  }

  /// False for loopback, private, link-local, carrier-grade NAT and reserved ranges.
  static func isPublicIPv4(_ octets: [UInt8]) -> Bool {
    guard octets.count == 4 else { return false }
    switch (octets[0], octets[1]) {
    case (0, _), (10, _), (127, _): return false
    case (100, 64...127): return false
    case (169, 254): return false
    case (172, 16...31): return false
    case (192, 168), (192, 0), (198, 18...19): return false
    case (224..., _): return false
    default: return true
    }
  }

  /// Whether every address `host` resolves to is public. A public-looking name can point at
  /// a private address, so this is checked before fetching. It blocks on DNS: call it off
  /// the main thread.
  static func resolvesToPublicAddresses(_ host: String) -> Bool {
    var hints = addrinfo()
    hints.ai_socktype = SOCK_STREAM
    var result: UnsafeMutablePointer<addrinfo>?
    guard getaddrinfo(host, nil, &hints, &result) == 0, result != nil else { return false }
    defer { freeaddrinfo(result) }

    var next = result
    var sawAddress = false
    while let info = next {
      defer { next = info.pointee.ai_next }
      guard let address = info.pointee.ai_addr else { continue }
      switch info.pointee.ai_family {
      case AF_INET:
        let raw = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
          $0.pointee.sin_addr.s_addr
        }
        let octets = withUnsafeBytes(of: raw) { Array($0) }
        guard isPublicIPv4(octets) else { return false }
        sawAddress = true
      case AF_INET6:
        let bytes = address.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) {
          withUnsafeBytes(of: $0.pointee.sin6_addr) { Array($0) }
        }
        guard isPublicIPv6(bytes) else { return false }
        sawAddress = true
      default:
        continue
      }
    }
    return sawAddress
  }

  static func isPublicIPv6(_ bytes: [UInt8]) -> Bool {
    guard bytes.count == 16 else { return false }
    // Unspecified and loopback.
    if bytes.dropLast().allSatisfy({ $0 == 0 }) { return false }
    // An IPv4 address carried in IPv6 (::ffff:a.b.c.d) is judged as IPv4.
    if bytes.prefix(10).allSatisfy({ $0 == 0 }), bytes[10] == 0xff, bytes[11] == 0xff {
      return isPublicIPv4(Array(bytes.suffix(4)))
    }
    // Unique local (fc00::/7), link-local (fe80::/10) and multicast (ff00::/8).
    if bytes[0] & 0xfe == 0xfc { return false }
    if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 { return false }
    return bytes[0] != 0xff
  }
}

/// The tools a spoken task can use, and what each one is allowed to do.
///
/// Echo is not sandboxed, so these handlers are the only limit on an agent. None reads files, and
/// the only command one can run is the hand-off script the user installed. Tools that change
/// something (open a page, run a Shortcut, paste) are limited to what the user set up or asked for
/// by voice.
@MainActor
struct AgentTools {
  /// The app the user was in when they spoke, for `paste_text`.
  let targetProcessIdentifier: pid_t?
  let settings: SettingsManager

  static let maxPageCharacters = 12_000
  static let maxPageBytes = 2_000_000
  static let handoffScriptName = "agent-handoff.sh"
  /// OpenRouter's name for its web search tool. `AnthropicMessages` swaps in Anthropic's.
  nonisolated static let openRouterWebSearch = "openrouter:web_search"
  /// A coding agent can work for a long time. Past this Echo stops waiting.
  static let handoffTimeout: TimeInterval = 15 * 60

  // MARK: - What the model is offered

  /// The Shortcuts the user allows agents to run, as typed in Settings.
  var allowedShortcuts: [String] {
    settings.agentShortcutNames
      .split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
  }

  /// Where the user's hand-off script lives. Echo can run scripts in this folder but cannot
  /// write to it: only the user can put one there.
  static var handoffScriptURL: URL? {
    (try? FileManager.default.url(
      for: .applicationScriptsDirectory, in: .userDomainMask, appropriateFor: nil, create: false))?
      .appendingPathComponent(handoffScriptName)
  }

  static var hasHandoffScript: Bool {
    handoffScriptURL.map { FileManager.default.isExecutableFile(atPath: $0.path) } ?? false
  }

  /// Tool definitions in the chat completions format. `webSearch` adds the provider's own
  /// search, which runs on their side.
  func definitions(webSearch: Bool) -> [[String: Any]] {
    func tool(
      _ name: String, _ description: String, _ properties: [String: [String: Any]],
      required: [String]
    ) -> [String: Any] {
      [
        "type": "function",
        "function": [
          "name": name, "description": description,
          "parameters": [
            "type": "object", "properties": properties, "required": required,
            "additionalProperties": false,
          ],
        ],
      ]
    }
    func text(_ description: String) -> [String: Any] {
      ["type": "string", "description": description]
    }

    var tools: [[String: Any]] = []
    if webSearch {
      tools.append(["type": Self.openRouterWebSearch, "parameters": ["max_results": 5]])
    }
    tools.append(
      tool(
        "fetch_url",
        "Fetch a public web page and return its text. Use it to read a page in full.",
        ["url": text("An http or https address on the public internet.")], required: ["url"]))
    if settings.agentHistoryAccess, settings.enableHistory {
      tools.append(
        tool(
          "search_dictations",
          "Search what the user has dictated before. Returns matching dictations with their date and app.",
          ["query": text("Words to look for.")], required: ["query"]))
    }
    tools.append(
      tool(
        "open_url",
        "Open a web page in the user's browser, or a mailto: link to start an email for them to review and send. Only when the task asks for something to be opened or drafted.",
        ["url": text("An https address or a mailto: link.")], required: ["url"]))
    tools.append(
      tool(
        "copy_to_clipboard",
        "Put text on the clipboard. Only when the task asks for a result to copy or paste.",
        ["text": text("The text to copy.")], required: ["text"]))
    if targetProcessIdentifier != nil {
      tools.append(
        tool(
          "paste_text",
          "Type text where the user's cursor was when they spoke. Only when the task asks for the result to be written or inserted there. Fails if they have moved to another app.",
          ["text": text("The text to insert.")], required: ["text"]))
    }
    let shortcuts = allowedShortcuts
    if !shortcuts.isEmpty {
      tools.append(
        tool(
          "run_shortcut",
          "Run one of the user's Shortcuts. Only when the task calls for what it does.",
          [
            "name": ["type": "string", "enum": shortcuts, "description": "The Shortcut to run."],
            "input": text("Text to pass to the Shortcut, if it takes any."),
          ], required: ["name"]))
    }
    if let description = handoffDescription {
      tools.append(
        tool(
          "hand_off_to_coding_agent", description,
          ["task": text("The whole task, written so it can be done without asking anything.")],
          required: ["task"]))
    }
    return tools
  }

  /// What the model is told about handing off programming tasks, or nil when it cannot.
  private var handoffDescription: String? {
    let handoff = settings.agentCodingHandoff
    switch handoff {
    case .off: return nil
    case .claude, .codex:
      guard handoff.isInstalled else { return nil }
      return
        "Open a programming task in \(handoff.label) on the user's Mac, typed in for them to check and send. Use it for work on code. It does not start by itself and nothing is reported back, so say it is ready to send, not that the work is done."
    case .script:
      guard Self.hasHandoffScript else { return nil }
      return
        "Give a programming task to the coding agent on the user's Mac, which can read and change files in their project. Returns its report. Use it for work on code; it can take several minutes."
    }
  }

  // MARK: - Running a tool

  /// Runs one tool call and returns what the model should be told. Failures come back as
  /// text too, so the model can try another way.
  func run(_ call: ChatReply.ToolCall) async -> String {
    let arguments = call.parsedArguments
    func argument(_ name: String) -> String? {
      (arguments[name] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    switch call.name {
    case "fetch_url":
      guard let address = argument("url"), let url = URL(string: address) else {
        return "Error: no usable url was given."
      }
      return await fetch(url)

    case "search_dictations":
      guard settings.agentHistoryAccess, settings.enableHistory else {
        return "Error: the user has not allowed agents to search their dictations."
      }
      guard let query = argument("query"), !query.isEmpty else { return "Error: no query." }
      return await searchDictations(query)

    case "open_url":
      guard let address = argument("url"), let url = URL(string: address),
        AgentURLPolicy.isOpenable(url)
      else { return "Error: only public web pages and mailto: links can be opened." }
      return NSWorkspace.shared.open(url) ? "Opened." : "Error: the link could not be opened."

    case "copy_to_clipboard":
      guard let text = argument("text"), !text.isEmpty else { return "Error: no text." }
      NSPasteboard.general.clearContents()
      return NSPasteboard.general.setString(text, forType: .string)
        ? "Copied." : "Error: the clipboard could not be changed."

    case "paste_text":
      guard let text = argument("text"), !text.isEmpty else { return "Error: no text." }
      return await paste(text)

    case "run_shortcut":
      guard let name = argument("name"),
        let allowed = allowedShortcuts.first(where: {
          $0.caseInsensitiveCompare(name) == .orderedSame
        })
      else { return "Error: that Shortcut is not on the user's list." }
      return runShortcut(allowed, input: argument("input"))

    case "hand_off_to_coding_agent":
      guard let task = argument("task"), !task.isEmpty else { return "Error: no task." }
      let handoff = settings.agentCodingHandoff
      switch handoff {
      case .off: return "Error: the user has not chosen where to send programming tasks."
      case .claude, .codex: return open(task, in: handoff)
      case .script: return await runHandoffScript(task)
      }

    default:
      return "Error: there is no tool called \(call.name)."
    }
  }

  /// A short description of a call for the Agents window, e.g. "Read example.com".
  static func describe(_ call: ChatReply.ToolCall) -> String {
    let arguments = call.parsedArguments
    func argument(_ name: String) -> String { (arguments[name] as? String) ?? "" }
    switch call.name {
    case "fetch_url":
      return "Read \(URL(string: argument("url"))?.host ?? argument("url"))"
    case "search_dictations": return "Searched dictations for “\(argument("query"))”"
    case "open_url":
      let url = URL(string: argument("url"))
      return url?.scheme == "mailto" ? "Started an email" : "Opened \(url?.host ?? "a page")"
    case "copy_to_clipboard": return "Copied to the clipboard"
    case "paste_text": return "Inserted text"
    case "run_shortcut": return "Ran the Shortcut “\(argument("name"))”"
    case "hand_off_to_coding_agent": return "Handed off to the coding agent"
    default: return call.name
    }
  }

  // MARK: - Web

  private func fetch(_ url: URL) async -> String {
    guard AgentURLPolicy.isPublicWebURL(url), let host = url.host else {
      return "Error: only pages on the public internet can be fetched."
    }
    let isPublic = await Task.detached(priority: .utility) {
      AgentURLPolicy.resolvesToPublicAddresses(host)
    }.value
    guard isPublic else { return "Error: that address is not on the public internet." }

    var request = URLRequest(url: url)
    request.timeoutInterval = 20
    request.setValue("text/html,text/plain,application/json;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
    // No cookies or cache: the page gets nothing that identifies the user.
    let session = URLSession(
      configuration: .ephemeral, delegate: PublicRedirectsOnly(), delegateQueue: nil)
    defer { session.finishTasksAndInvalidate() }

    do {
      let (bytes, response) = try await session.bytes(for: request)
      guard let http = response as? HTTPURLResponse else { return "Error: no response." }
      guard (200..<300).contains(http.statusCode) else {
        return "Error: the page answered with HTTP \(http.statusCode)."
      }
      let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
      guard type.isEmpty || type.contains("text") || type.contains("json") || type.contains("xml")
      else { return "Error: not a text page (\(type))." }

      var data = Data()
      data.reserveCapacity(min(Int(max(response.expectedContentLength, 0)), Self.maxPageBytes))
      for try await byte in bytes {
        data.append(byte)
        if data.count >= Self.maxPageBytes { break }
      }
      let raw = String(decoding: data, as: UTF8.self)
      let text = type.contains("html") || raw.range(of: "<html", options: .caseInsensitive) != nil
        ? Self.readableText(fromHTML: raw) : raw
      guard !text.isEmpty else { return "The page has no readable text." }
      return text.count > Self.maxPageCharacters
        ? String(text.prefix(Self.maxPageCharacters)) + "\n[The page continues; this is its first part.]"
        : text
    } catch {
      return "Error: \(error.localizedDescription)"
    }
  }

  /// The text of an HTML page, without scripts, styles or markup.
  nonisolated static func readableText(fromHTML html: String) -> String {
    func replacing(_ pattern: String, with replacement: String, in text: String) -> String {
      text.replacingOccurrences(
        of: pattern, with: replacement, options: [.regularExpression, .caseInsensitive])
    }
    var text = html
    // (?s) lets "." cross line breaks, so a whole block is removed.
    for element in ["script", "style", "noscript", "svg", "template", "head"] {
      text = replacing("(?s)<\(element)\\b.*?</\(element)\\s*>", with: " ", in: text)
    }
    text = replacing("(?s)<!--.*?-->", with: " ", in: text)
    text = replacing("<br\\s*/?>", with: "\n", in: text)
    text = replacing("</(p|div|li|tr|h[1-6]|section|article|blockquote|pre|ul|ol|table)\\s*>", with: "\n", in: text)
    text = replacing("<[^>]+>", with: " ", in: text)

    let entities = [
      "&nbsp;": " ", "&amp;": "&", "&lt;": "<", "&gt;": ">", "&quot;": "\"", "&#39;": "'",
      "&apos;": "'", "&mdash;": "-", "&ndash;": "-", "&hellip;": "...", "&rsquo;": "'",
      "&lsquo;": "'", "&ldquo;": "\"", "&rdquo;": "\"",
    ]
    for (entity, character) in entities {
      text = text.replacingOccurrences(of: entity, with: character)
    }
    let lines = text.components(separatedBy: .newlines).map {
      $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }
    return ScreenContext.tidy(lines)
  }

  // MARK: - History

  private func searchDictations(_ query: String) async -> String {
    guard case .success(let results) = await HistoryRepository.shared.searchWithSnippets(
      query: query, limit: 8), !results.isEmpty
    else { return "No dictations match." }
    let formatter = DateFormatter()
    formatter.dateFormat = "yyyy-MM-dd HH:mm"
    return results.map { row, _ in
      let place = row.applicationContext.map { ", \($0)" } ?? ""
      return "[\(formatter.string(from: row.timestamp))\(place)] \(ScreenContext.clip(row.keptText, to: 600))"
    }.joined(separator: "\n\n")
  }

  // MARK: - Actions

  private func paste(_ text: String) async -> String {
    guard let targetProcessIdentifier,
      NSWorkspace.shared.frontmostApplication?.processIdentifier == targetProcessIdentifier
    else {
      return "Error: the user has moved to another app. Give them the text in your answer instead."
    }
    let outcome = await PasteService.shared.pasteToFocusedApp(
      text, targetProcessIdentifier: targetProcessIdentifier,
      restoreClipboard: settings.restoreClipboard)
    switch outcome {
    case .posted: return "Pasted."
    case .cancelled: return "Error: the paste was cancelled."
    case .failed(let failure, _): return "Error: \(failure.message)"
    }
  }

  private func runShortcut(_ name: String, input: String?) -> String {
    var components = URLComponents()
    components.scheme = "shortcuts"
    components.host = "run-shortcut"
    components.queryItems = [URLQueryItem(name: "name", value: name)]
    if let input, !input.isEmpty {
      components.queryItems?.append(URLQueryItem(name: "input", value: "text"))
      components.queryItems?.append(URLQueryItem(name: "text", value: input))
    }
    guard let url = components.url, NSWorkspace.shared.open(url) else {
      return "Error: the Shortcut could not be started."
    }
    return "Started. Shortcuts does not report back what it did."
  }

  /// Opens the task in a coding app, with the project folder the user chose.
  private func open(_ task: String, in app: CodingHandoff) -> String {
    guard task.count <= CodingHandoff.maxTaskCharacters else {
      return "Error: the task is too long. Keep it under \(CodingHandoff.maxTaskCharacters) characters."
    }
    guard let link = app.link(task: task, folder: settings.agentWorkingDirectory),
      NSWorkspace.shared.open(link)
    else { return "Error: \(app.label) could not be opened." }
    return "Opened in \(app.label), ready for the user to check and send. It has not started."
  }

  /// Runs the user's hand-off script with the task and the working folder they chose.
  private func runHandoffScript(_ task: String) async -> String {
    guard let scriptURL = Self.handoffScriptURL, Self.hasHandoffScript else {
      return "Error: no hand-off script is installed."
    }
    do {
      let unixTask = try NSUserUnixTask(url: scriptURL)
      let output = Pipe()
      unixTask.standardOutput = output.fileHandleForWriting
      unixTask.standardError = output.fileHandleForWriting

      // Read as it arrives: a full pipe would stall the script.
      let collected = OutputCollector()
      output.fileHandleForReading.readabilityHandler = { handle in
        collected.append(handle.availableData)
      }
      defer { output.fileHandleForReading.readabilityHandler = nil }

      let directory = settings.agentWorkingDirectory.trimmingCharacters(in: .whitespaces)
      // Whichever comes first answers: the script finishing, or the time limit.
      let finished: Result<Error?, HandoffError> = await withCheckedContinuation { continuation in
        let gate = OnceGate()
        unixTask.execute(withArguments: [task, directory]) { error in
          if gate.claim() { continuation.resume(returning: .success(error)) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.handoffTimeout) {
          if gate.claim() { continuation.resume(returning: .failure(.timedOut)) }
        }
      }
      let failure = try finished.get()
      try? output.fileHandleForWriting.close()

      let text = collected.text.trimmingCharacters(in: .whitespacesAndNewlines)
      let report = ScreenContext.clip(text, to: 8_000)
      if let failure {
        return "Error: the coding agent stopped (\(failure.localizedDescription)).\n\(report)"
      }
      return report.isEmpty ? "The coding agent finished without a report." : report
    } catch HandoffError.timedOut {
      return "Error: the coding agent was still working after \(Int(Self.handoffTimeout / 60)) minutes. It may still finish."
    } catch {
      return "Error: \(error.localizedDescription)"
    }
  }

  private enum HandoffError: Error { case timedOut }
}

/// Gathers a script's output as it is written, from the pipe's reading queue.
private final class OutputCollector: @unchecked Sendable {
  private let lock = NSLock()
  private var data = Data()

  func append(_ chunk: Data) {
    lock.lock()
    data.append(chunk)
    lock.unlock()
  }

  var text: String {
    lock.lock()
    defer { lock.unlock() }
    return String(decoding: data, as: UTF8.self)
  }
}

/// Lets exactly one of several racing callbacks go ahead.
private final class OnceGate: @unchecked Sendable {
  private let lock = NSLock()
  private var claimed = false

  func claim() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    if claimed { return false }
    claimed = true
    return true
  }
}

/// Stops a fetch that is redirected off the public internet.
private final class PublicRedirectsOnly: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest
  ) async -> URLRequest? {
    guard let url = request.url, AgentURLPolicy.isPublicWebURL(url), let host = url.host,
      AgentURLPolicy.resolvesToPublicAddresses(host)
    else { return nil }
    return request
  }
}
