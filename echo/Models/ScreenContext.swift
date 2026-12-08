import Foundation

/// What was on screen in the app the user was dictating into: enough for a model to spell
/// names the way they appear there, or to write a reply to the message in view.
struct ScreenContext: Equatable, Codable {
  var appName: String?
  var bundleID: String?
  var windowTitle: String?
  /// What the focused text field already holds.
  var fieldText: String?
  var selectedText: String?
  /// Other text visible in the window, top to bottom.
  var visibleText: String?

  /// Limits on what is kept, in characters. Text is cut from the middle, which keeps the top
  /// of a document and the latest messages of a conversation.
  static let maxFieldCharacters = 1_500
  static let maxSelectedCharacters = 1_000
  static let maxVisibleCharacters = 4_000

  /// True when there is nothing a model could use beyond the app's name.
  var hasText: Bool {
    [windowTitle, fieldText, selectedText, visibleText].contains { !($0 ?? "").isEmpty }
  }

  /// The context laid out for a model prompt, or nil when there is nothing to show.
  func promptBlock() -> String? {
    var lines: [String] = []
    if let appName, !appName.isEmpty { lines.append("App: \(appName)") }
    if let windowTitle, !windowTitle.isEmpty { lines.append("Window: \(windowTitle)") }
    if let selectedText, !selectedText.isEmpty {
      lines.append("Selected text:\n\(Self.clip(selectedText, to: Self.maxSelectedCharacters))")
    }
    if let fieldText, !fieldText.isEmpty {
      lines.append(
        "Already in the text field:\n\(Self.clip(fieldText, to: Self.maxFieldCharacters))")
    }
    if let visibleText, !visibleText.isEmpty {
      lines.append(
        "Visible in the window:\n\(Self.clip(visibleText, to: Self.maxVisibleCharacters))")
    }
    guard hasText else { return nil }
    return "<screen_context>\n\(lines.joined(separator: "\n\n"))\n</screen_context>"
  }

  /// `text` cut to `limit` characters by removing its middle. The end gets the larger
  /// share: in a conversation or a draft, the most recent text matters most.
  static func clip(_ text: String, to limit: Int) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard trimmed.count > limit, limit > 20 else { return trimmed }
    let head = limit / 4
    let tail = limit - head
    return "\(trimmed.prefix(head))\n[…]\n\(trimmed.suffix(tail))"
  }

  /// Lines of text with blank lines and repeats of the line before removed, which is how
  /// window text read through Accessibility or OCR tends to arrive.
  static func tidy(_ lines: [String]) -> String {
    var kept: [String] = []
    for line in lines {
      let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !trimmed.isEmpty, trimmed != kept.last else { continue }
      kept.append(trimmed)
    }
    return kept.joined(separator: "\n")
  }
}
