import Foundation

/// Reads what the user said while a draft was on screen: take it, drop it, or change it.
enum DraftSteer {
  enum Action: Equatable {
    /// Paste the draft as it stands.
    case accept
    /// Throw the draft away.
    case dismiss
    /// Rewrite the draft as described.
    case revise(String)
  }

  private static let acceptPhrases: Set<String> = [
    "yes", "yeah", "yep", "yup", "ok", "okay", "sure", "good", "great", "perfect", "fine",
    "send", "send it", "insert", "insert it", "paste", "paste it", "use it",
    "use that", "do it", "go", "go ahead",
    "looks good", "sounds good", "thats good", "thats fine", "thats great", "thats perfect",
    "that works", "works", "yes please", "yes send it", "yes insert it", "yes paste it", "ship it",
  ]

  private static let dismissPhrases: Set<String> = [
    "no", "nope", "nah", "cancel", "dismiss", "discard", "delete", "delete it", "never mind",
    "nevermind", "forget it", "scrap it", "scrap that", "stop", "close", "no thanks",
    "no thank you", "dont", "dont send it", "dont send", "leave it",
  ]

  /// A steer of a few words that is exactly a yes or a no is an answer. Anything else is a
  /// change to make, including "no, decline politely": only the bare word dismisses.
  static func interpret(_ spoken: String) -> Action {
    let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
    let phrase = normalise(trimmed)
    if acceptPhrases.contains(phrase) { return .accept }
    if dismissPhrases.contains(phrase) { return .dismiss }
    return .revise(trimmed)
  }

  /// Lower case, with punctuation and apostrophes removed and spaces collapsed.
  static func normalise(_ text: String) -> String {
    let kept = text.lowercased().unicodeScalars.filter {
      CharacterSet.letters.contains($0) || CharacterSet.whitespaces.contains($0)
    }
    return String(String.UnicodeScalarView(kept))
      .split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
