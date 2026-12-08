import Foundation

/// Decides whether a dictation is a task for an agent. It is one only when it opens with
/// the keyword, so ordinary dictation can never start an agent by accident.
enum AgentTrigger {
  static let defaultKeyword = "Hey Echo"

  /// The task spoken after the keyword, or nil when `transcript` does not open with it.
  /// An empty string means the keyword was said with nothing after it.
  ///
  /// Matching ignores case and punctuation. A word also matches when it sounds the same
  /// ("Eko", "Ecco") or, at four letters or more, is one letter out, which covers how speech
  /// models mishear a short name.
  static func task(in transcript: String, keyword: String) -> String? {
    let keywordWords = words(keyword).map(\.word)
    guard !keywordWords.isEmpty else { return nil }
    let spoken = words(transcript)
    guard spoken.count >= keywordWords.count else { return nil }

    for (expected, heard) in zip(keywordWords, spoken) {
      guard matches(expected, heard.word) else { return nil }
    }

    let string = transcript as NSString
    let end = NSMaxRange(spoken[keywordWords.count - 1].range)
    let rest = string.substring(from: end)
    return rest.trimmingCharacters(in: separators)
  }

  /// A keyword worth listening for: one to four words, at least four letters in all. A
  /// shorter one would match the start of ordinary sentences.
  static func isUsable(_ keyword: String) -> Bool {
    let keywordWords = words(keyword).map(\.word)
    return (1...4).contains(keywordWords.count) && keywordWords.joined().count >= 4
  }

  // MARK: - Matching

  /// Punctuation and spaces that may sit between the keyword and the task.
  private static let separators = CharacterSet.whitespacesAndNewlines.union(.punctuationCharacters)

  private static let wordPattern = try! NSRegularExpression(pattern: #"[\p{L}\p{N}]+"#)

  /// Each word of `text`, lower-cased and without accents, with its place in it.
  private static func words(_ text: String) -> [(word: String, range: NSRange)] {
    let string = text as NSString
    return wordPattern.matches(in: text, range: NSRange(location: 0, length: string.length)).map {
      let word = string.substring(with: $0.range)
        .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
      return (word, $0.range)
    }
  }

  private static func matches(_ expected: String, _ heard: String) -> Bool {
    if expected == heard || soundKey(expected) == soundKey(heard) { return true }
    guard expected.count >= 4 else { return false }
    return TextScoring.editDistance(expected.map(String.init), heard.map(String.init)) <= 1
  }

  /// A rough spelling of how a word sounds: the hard c spelt one way, and no doubled letters.
  /// "echo", "eko", "ecco" and "ekko" all come out as "eko".
  private static func soundKey(_ word: String) -> String {
    let hardC = ["ch", "ck", "c", "q"].reduce(word) { $0.replacingOccurrences(of: $1, with: "k") }
    return hardC.reduce(into: "") { key, letter in
      if key.last != letter { key.append(letter) }
    }
  }
}
