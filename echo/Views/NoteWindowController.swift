import AppKit
import WebKit

/// Shows an exported note in its own window, where entries can be deleted. The page is the
/// same `note.html` written to disk; it posts `delete` and `undo` messages to Echo through
/// the `note` message handler, and Echo rewrites the files and reloads the page.
@MainActor
final class NoteWindowController: NSObject, NSWindowDelegate, WKNavigationDelegate, WKUIDelegate,
  WKScriptMessageHandler
{
  /// Open note windows, kept alive until they close.
  private static var open: [NoteWindowController] = []

  static func show(_ document: NoteDocument) {
    let controller = NoteWindowController(document: document)
    open.append(controller)
    controller.window.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
  }

  private let document: NoteDocument
  private let window: NSWindow
  private let webView: WKWebView

  private init(document: NoteDocument) {
    self.document = document

    let configuration = WKWebViewConfiguration()
    let contentController = WKUserContentController()
    configuration.userContentController = contentController
    webView = WKWebView(frame: .zero, configuration: configuration)

    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 820, height: 900),
      styleMask: [.titled, .closable, .miniaturizable, .resizable],
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.contentMinSize = NSSize(width: 420, height: 320)
    window.contentView = webView

    super.init()

    // A weak proxy: the content controller would otherwise keep this controller alive.
    contentController.add(WeakMessageHandler(self), name: "note")
    webView.navigationDelegate = self
    webView.uiDelegate = self
    window.delegate = self
    updateTitle()

    // Each note opens a little below and right of the last one.
    if let last = Self.open.last?.window {
      window.setFrame(last.frame, display: false)
      window.setFrameTopLeftPoint(
        window.cascadeTopLeft(from: NSPoint(x: last.frame.minX, y: last.frame.maxY)))
    } else {
      if !window.setFrameUsingName("EchoNoteWindow") { window.center() }
      window.setFrameAutosaveName("EchoNoteWindow")
    }

    document.onChange = { [weak self] in self?.reload() }
    load(state: nil)
  }

  private func updateTitle() {
    window.title = document.summary.changeTitle ?? "Echo Note"
  }

  /// Loads the note, handing the page a view and scroll position to restore before it paints.
  private func load(state: String?) {
    let contentController = webView.configuration.userContentController
    contentController.removeAllUserScripts()
    if let state {
      contentController.addUserScript(WKUserScript(
        source: "window.__echoNoteState = \(state);",
        injectionTime: .atDocumentStart,
        forMainFrameOnly: true))
    }
    webView.loadFileURL(document.htmlURL, allowingReadAccessTo: document.directory)
  }

  private func reload() {
    updateTitle()
    webView.evaluateJavaScript("echoNoteState()") { [weak self] result, _ in
      let state = result.flatMap { try? JSONSerialization.data(withJSONObject: $0) }
        .map { String(decoding: $0, as: UTF8.self) }
      self?.load(state: state)
    }
  }

  // MARK: - WKScriptMessageHandler

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    guard message.frameInfo.isMainFrame,
      let body = message.body as? [String: Any],
      let action = body["action"] as? String
    else { return }

    switch action {
    case "delete":
      guard let id = (body["id"] as? String).flatMap(UUID.init(uuidString:)) else { return }
      document.deleteEntry(id: id)
    case "undo":
      document.undoDelete()
    default:
      break
    }
  }

  // MARK: - WKNavigationDelegate

  /// The note itself loads here. A clicked screenshot opens in Preview and a web link in the
  /// browser; nothing else is followed.
  func webView(
    _ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
    decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
  ) {
    guard let url = navigationAction.request.url else { return decisionHandler(.cancel) }
    if url.isFileURL, url.standardizedFileURL.path == document.htmlURL.standardizedFileURL.path {
      return decisionHandler(.allow)
    }
    decisionHandler(.cancel)
    openOutside(url)
  }

  // MARK: - WKUIDelegate

  /// Links with `target="_blank"` (the screenshots) arrive here rather than as navigations.
  func webView(
    _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
    for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures
  ) -> WKWebView? {
    if let url = navigationAction.request.url { openOutside(url) }
    return nil
  }

  private func openOutside(_ url: URL) {
    let insideNote = url.isFileURL
      && url.standardizedFileURL.path.hasPrefix(document.directory.standardizedFileURL.path + "/")
    if insideNote || url.scheme == "https" || url.scheme == "http" {
      NSWorkspace.shared.open(url)
    }
  }

  // MARK: - NSWindowDelegate

  func windowWillClose(_ notification: Notification) {
    document.onChange = nil
    document.close()
    webView.configuration.userContentController.removeScriptMessageHandler(forName: "note")
    Self.open.removeAll { $0 === self }
  }
}

/// Forwards script messages without retaining the real handler.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
  weak var target: WKScriptMessageHandler?

  init(_ target: WKScriptMessageHandler) {
    self.target = target
  }

  func userContentController(
    _ userContentController: WKUserContentController, didReceive message: WKScriptMessage
  ) {
    target?.userContentController(userContentController, didReceive: message)
  }
}
