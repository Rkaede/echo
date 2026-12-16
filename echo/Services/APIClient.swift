import Foundation

/// Client for the OpenAI-compatible endpoints on Groq and OpenRouter, and for Anthropic's
/// Messages API (assistant models only).
class APIClient {
  static let shared = APIClient(recordCost: CostRepository.record)

  /// One session for Echo's lifetime, so repeated requests can reuse a warm connection
  /// (DNS, TCP and TLS already done). Reuse is opportunistic: macOS or the server may close an
  /// idle connection at any time and URLSession reconnects on demand. Nothing is sent to keep
  /// it open. Keys travel on each request only; nothing is cached or stored by the session.
  let session: URLSession

  private let loggerCategory = "APIClient"

  /// Told what each successful request cost. Only the shared client has one, so a client made
  /// for a test leaves the database alone.
  private let recordCost: ((APICost) -> Void)?

  init(
    session: URLSession = APIClient.makeSession(), recordCost: ((APICost) -> Void)? = nil
  ) {
    self.session = session
    self.recordCost = recordCost
  }

  static func makeSession() -> URLSession {
    let configuration = URLSessionConfiguration.default
    configuration.urlCache = nil
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.urlCredentialStorage = nil
    configuration.httpCookieStorage = nil
    configuration.httpShouldSetCookies = false
    return URLSession(configuration: configuration)
  }

  /// Sends a request on the shared session and reports its timing. Each call has its own
  /// delegate, so overlapping requests (long recordings are sent in parts) never share timing.
  func send(_ request: URLRequest) async throws -> (Data, URLResponse, HTTPRequestTiming?) {
    let collector = TaskMetricsCollector()
    let (data, response) = try await session.data(for: request, delegate: collector)
    let timing = collector.timing
    if let timing {
      log(
        "HTTP \(request.url?.host ?? "?") \(timing.logDescription)",
        category: loggerCategory, level: .info)
    }
    return (data, response, timing)
  }

  func transcribeAudio(
    fileURL: URL,
    apiKey: String,
    model: String,
    provider: APIProvider = .groq,
    extraFields: [String: String] = [:],
    timeout: TimeInterval? = nil
  ) async throws -> TranscriptionResultWithTiming {
    guard let url = provider.transcriptionURL else { throw APIError.invalidURL }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    for (header, value) in provider.additionalHeaders {
      request.setValue(value, forHTTPHeaderField: header)
    }
    if let timeout {
      request.timeoutInterval = timeout
    }

    let builder = MultipartFormDataBuilder()
    request.setValue(builder.contentType, forHTTPHeaderField: "Content-Type")

    let audioData = try Data(contentsOf: fileURL)
    builder.addFileField(
      name: "file", filename: "recording.wav", contentType: "audio/wav", data: audioData)
    for (name, value) in Self.transcriptionFields(
      model: model, provider: provider, extraFields: extraFields)
    {
      builder.addTextField(name: name, value: value)
    }

    request.httpBody = builder.build()

    let (data, response, timing) = try await send(request)

    guard let httpResponse = response as? HTTPURLResponse else {
      throw APIError.invalidResponse
    }

    guard httpResponse.statusCode == 200 else {
      let errorMessage = String(data: data, encoding: .utf8) ?? "Unknown error"
      throw APIError.httpError(statusCode: httpResponse.statusCode, message: errorMessage)
    }

    // 16 kHz, 16-bit mono.
    if let cost = APICost.transcription(
      reply: data, provider: provider, model: model,
      audioSeconds: Double(audioData.count) / Double(ScribeProtocol.bytesPerSecond))
    {
      recordCost?(cost)
    }

    let result = try JSONDecoder().decode(TranscriptionResult.self, from: data)

    // The legacy fields keep their meaning for history: sending the request, receiving the
    // response, and the whole exchange. Server work is the gap between the first two.
    return TranscriptionResultWithTiming(
      result: result,
      uploadTime: timing?.requestTransfer ?? 0,
      downloadTime: timing?.responseTransfer ?? 0,
      totalNetworkTime: timing?.total ?? 0,
      httpTiming: timing
    )
  }

  func postProcessText(
    messages: [ChatMessage],
    apiKey: String,
    model: String,
    provider: APIProvider = .groq,
    requestOptions: [String: Any] = [:],
    purpose: CostPurpose
  ) async throws -> String {
    var request = URLRequest(url: provider.chatURL)
    request.httpMethod = "POST"
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (header, value) in provider.additionalHeaders {
      request.setValue(value, forHTTPHeaderField: header)
    }
    request.httpBody = try JSONSerialization.data(
      withJSONObject: Self.chatRequestBody(
        model: model, messages: messages, requestOptions: requestOptions))

    let (data, response, _) = try await send(request)

    guard let httpResponse = response as? HTTPURLResponse else {
      throw APIError.invalidResponse
    }

    guard httpResponse.statusCode == 200 else {
      let errorMessage = String(data: data, encoding: .utf8) ?? "Unknown error"
      throw APIError.httpError(statusCode: httpResponse.statusCode, message: errorMessage)
    }

    // Before the reply is read: one that was cut off has been paid for all the same.
    if let cost = APICost.chat(reply: data, purpose: purpose, provider: provider, model: model) {
      recordCost?(cost)
    }
    return try Self.chatContent(from: data)
  }

  /// A chat completion with free-form messages, for the assistant features: tool calls, tool
  /// results and JSON replies, which `ChatMessage` cannot express. `body` holds every request
  /// field but the model (`messages`, and `tools`, `response_format` or `max_tokens` as needed).
  func chat(
    model: AssistantModelOption,
    apiKey: String,
    body: [String: Any],
    purpose: CostPurpose,
    timeout: TimeInterval = 120
  ) async throws -> ChatReply {
    let isAnthropic = model.provider == .anthropic
    var request = URLRequest(url: model.provider.chatURL)
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    let authorization = model.provider.authorizationHeader(apiKey)
    request.setValue(authorization.value, forHTTPHeaderField: authorization.field)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (header, value) in model.provider.additionalHeaders {
      request.setValue(value, forHTTPHeaderField: header)
    }
    if isAnthropic {
      // Sorted keys, so a conversation's earlier turns are written the same way each time
      // they are sent back.
      request.httpBody = try JSONSerialization.data(
        withJSONObject: AnthropicMessages.requestBody(
          model: model.apiModel, options: model.requestOptions, body: body),
        options: [.sortedKeys])
    } else {
      var payload: [String: Any] = ["model": model.apiModel, "stream": false]
      payload.merge(model.requestOptions) { _, option in option }
      payload.merge(body) { _, field in field }
      request.httpBody = try JSONSerialization.data(withJSONObject: payload)
    }

    let (data, response, _) = try await send(request)
    guard let httpResponse = response as? HTTPURLResponse else {
      throw APIError.invalidResponse
    }
    guard httpResponse.statusCode == 200 else {
      let errorMessage =
        (isAnthropic ? AnthropicMessages.errorMessage(from: data) : nil)
        ?? String(data: data, encoding: .utf8) ?? "Unknown error"
      throw APIError.httpError(statusCode: httpResponse.statusCode, message: errorMessage)
    }
    if let cost = APICost.chat(
      reply: data, purpose: purpose, provider: model.provider, model: model.apiModel)
    {
      recordCost?(cost)
    }
    return isAnthropic ? try AnthropicMessages.reply(from: data) : try ChatReply(responseBody: data)
  }

  /// The reply text from a chat completion response body.
  static func chatContent(from data: Data) throws -> String {
    let chatResponse = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)

    guard let firstChoice = chatResponse.choices.first else {
      throw APIError.invalidResponse
    }

    // Hitting max_tokens returns the text so far. Pasting it would silently drop the end
    // of the dictation, so report it and let the caller use the raw transcript.
    if firstChoice.finishReason == "length" {
      throw PostProcessingError.truncated
    }
    return firstChoice.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Text fields for a transcription request, in the order they are sent. Groq's
  /// `verbose_json` adds the segment confidence `SpeechGate` uses. OpenRouter requests send
  /// only the fields Echo's benchmark used, and its plain JSON response carries the text.
  static func transcriptionFields(
    model: String, provider: APIProvider, extraFields: [String: String]
  ) -> [(name: String, value: String)] {
    var fields: [(name: String, value: String)] = [("model", model)]
    if provider == .groq {
      fields.append(("response_format", "verbose_json"))
    }
    fields += extraFields.sorted { $0.key < $1.key }.map { (name: $0.key, value: $0.value) }
    return fields
  }

  /// JSON body for a chat completion. Built as a dictionary so provider-specific fields
  /// (Groq's `reasoning_effort`, OpenRouter's `reasoning` and `provider`) can be merged in.
  static func chatRequestBody(
    model: String, messages: [ChatMessage], requestOptions: [String: Any]
  ) -> [String: Any] {
    var body: [String: Any] = [
      "model": model,
      "messages": messages.map { ["role": $0.role, "content": $0.content] },
      // A cap, not a target: reasoning models spend part of it before the text. Long
      // transcripts are cleaned up in chunks, so each request stays well under it.
      "max_tokens": 2048,
      "stream": false,
      // No temperature by default: Google has deprecated it for Gemini 3.5 models. Models
      // that need one set it in their request options.
    ]
    body.merge(requestOptions) { _, option in option }
    return body
  }
}

/// The first choice of a chat completion: its text, and any tools the model asked to run.
struct ChatReply {
  struct ToolCall: Equatable {
    let id: String
    let name: String
    /// The arguments as the model wrote them: a JSON object, in a string.
    let arguments: String

    /// The arguments as a dictionary. Empty when the model sent none or they do not parse.
    var parsedArguments: [String: Any] {
      guard let data = arguments.data(using: .utf8),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return [:] }
      return object
    }
  }

  let content: String
  let toolCalls: [ToolCall]
  /// `finish_reason`, or Anthropic's `stop_reason`.
  let finishReason: String?
  /// The assistant message as received, to append to the conversation before tool results.
  let message: [String: Any]
  /// Anthropic only: the container its search ran in, to name in the task's later requests.
  var container: String? = nil

  /// The JSON object in the reply. Models asked for JSON sometimes wrap it in a code fence
  /// or a sentence, so this reads from the first `{` to the last `}`.
  func jsonObject() -> [String: Any]? {
    guard let start = content.firstIndex(of: "{"), let end = content.lastIndex(of: "}"),
      start < end,
      let data = String(content[start...end]).data(using: .utf8)
    else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }
}

extension ChatReply {
  /// A chat completion response from Groq or OpenRouter.
  init(responseBody data: Data) throws {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let choice = (root["choices"] as? [[String: Any]])?.first,
      let message = choice["message"] as? [String: Any]
    else { throw APIError.invalidResponse }

    let toolCalls: [ToolCall] = (message["tool_calls"] as? [[String: Any]] ?? []).compactMap {
      call in
      guard let id = call["id"] as? String,
        let function = call["function"] as? [String: Any],
        let name = function["name"] as? String
      else { return nil }
      return ToolCall(id: id, name: name, arguments: function["arguments"] as? String ?? "{}")
    }
    self.init(
      content: (message["content"] as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines),
      toolCalls: toolCalls, finishReason: choice["finish_reason"] as? String, message: message)
  }
}

struct TranscriptionResultWithTiming {
  let result: TranscriptionResult
  let uploadTime: TimeInterval
  let downloadTime: TimeInterval
  let totalNetworkTime: TimeInterval
  /// The HTTP request's phases; nil for a live transcription or when none were collected.
  var httpTiming: HTTPRequestTiming? = nil
}

/// Where one HTTP request's time went, from `URLSessionTaskMetrics`. All in seconds. Phases
/// that did not happen (no DNS lookup on a reused connection) are nil.
struct HTTPRequestTiming: Equatable {
  var domainLookup: TimeInterval?
  var connect: TimeInterval?
  var secureConnection: TimeInterval?
  /// Sending the request, body included.
  var requestTransfer: TimeInterval
  /// From the end of the request to the first byte of the response: mostly server work.
  var waiting: TimeInterval
  /// Receiving the response.
  var responseTransfer: TimeInterval
  /// The whole task, from creation to completion.
  var total: TimeInterval
  var reusedConnection: Bool
  var networkProtocol: String?

  /// Reads the last transaction (the one that produced the response; earlier ones are
  /// redirects or retries).
  init?(metrics: URLSessionTaskMetrics) {
    guard let transaction = metrics.transactionMetrics.last else { return nil }
    func span(_ start: Date?, _ end: Date?) -> TimeInterval? {
      guard let start, let end else { return nil }
      return max(0, end.timeIntervalSince(start))
    }
    self.init(
      domainLookup: span(transaction.domainLookupStartDate, transaction.domainLookupEndDate),
      connect: span(transaction.connectStartDate, transaction.connectEndDate),
      secureConnection: span(
        transaction.secureConnectionStartDate, transaction.secureConnectionEndDate),
      requestTransfer: span(transaction.requestStartDate, transaction.requestEndDate) ?? 0,
      waiting: span(transaction.requestEndDate, transaction.responseStartDate) ?? 0,
      responseTransfer: span(transaction.responseStartDate, transaction.responseEndDate) ?? 0,
      total: metrics.taskInterval.duration,
      reusedConnection: transaction.isReusedConnection,
      networkProtocol: transaction.networkProtocolName)
  }

  init(
    domainLookup: TimeInterval? = nil, connect: TimeInterval? = nil,
    secureConnection: TimeInterval? = nil, requestTransfer: TimeInterval,
    waiting: TimeInterval, responseTransfer: TimeInterval, total: TimeInterval,
    reusedConnection: Bool, networkProtocol: String? = nil
  ) {
    self.domainLookup = domainLookup
    self.connect = connect
    self.secureConnection = secureConnection
    self.requestTransfer = requestTransfer
    self.waiting = waiting
    self.responseTransfer = responseTransfer
    self.total = total
    self.reusedConnection = reusedConnection
    self.networkProtocol = networkProtocol
  }

  /// Milliseconds per phase, for the log. No URLs beyond the host, no headers, no bodies.
  var logDescription: String {
    func ms(_ value: TimeInterval?) -> String {
      value.map { String(format: "%.0f", $0 * 1000) } ?? "-"
    }
    return "reused=\(reusedConnection) proto=\(networkProtocol ?? "?") dns=\(ms(domainLookup))ms "
      + "connect=\(ms(connect))ms tls=\(ms(secureConnection))ms send=\(ms(requestTransfer))ms "
      + "wait=\(ms(waiting))ms receive=\(ms(responseTransfer))ms total=\(ms(total))ms"
  }
}

/// A per-task delegate that keeps the task's metrics. Each request gets its own, so no timing
/// is shared between concurrent requests.
final class TaskMetricsCollector: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private let lock = NSLock()
  private var collected: HTTPRequestTiming?

  var timing: HTTPRequestTiming? {
    lock.lock()
    defer { lock.unlock() }
    return collected
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics
  ) {
    let timing = HTTPRequestTiming(metrics: metrics)
    lock.lock()
    collected = timing
    lock.unlock()
  }
}

enum APIError: LocalizedError {
  case invalidURL
  case invalidResponse
  case httpError(statusCode: Int, message: String)

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      return "Invalid API URL"
    case .invalidResponse:
      return "Invalid response from server"
    case .httpError(let statusCode, let message):
      return "HTTP Error \(statusCode): \(message)"
    }
  }
}
