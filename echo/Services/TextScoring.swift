import Foundation

/// Word-level comparison of two texts, as the user would see them pasted. It follows the
/// `fmt_wer` measure in Echo's benchmark (`data/stt-eval/score.py`): case is kept and each
/// punctuation mark counts as a word, so a missing question mark or a name in the wrong case
/// is an error.
enum TextScoring {
  private static let tokenPattern = try! NSRegularExpression(pattern: #"[\w'’.-]*\w|[^\w\s]"#)

  static func tokens(_ text: String) -> [String] {
    let range = NSRange(text.startIndex..., in: text)
    return tokenPattern.matches(in: text, range: range).compactMap {
      Range($0.range, in: text).map { String(text[$0]) }
    }
  }

  /// The fewest words to substitute, insert or delete to turn `a` into `b`.
  static func editDistance(_ a: [String], _ b: [String]) -> Int {
    guard !a.isEmpty else { return b.count }
    guard !b.isEmpty else { return a.count }
    var previous = Array(0...b.count)
    var current = [Int](repeating: 0, count: b.count + 1)
    for i in 1...a.count {
      current[0] = i
      for j in 1...b.count {
        let substitution = previous[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)
        current[j] = min(substitution, previous[j] + 1, current[j - 1] + 1)
      }
      swap(&previous, &current)
    }
    return previous[b.count]
  }

  /// Word errors in `hypothesis` against `reference`, and the reference's word count.
  static func wordErrors(reference: String, hypothesis: String) -> (errors: Int, words: Int) {
    let referenceTokens = tokens(reference)
    return (editDistance(referenceTokens, tokens(hypothesis)), referenceTokens.count)
  }

  /// Word error rate of `hypothesis` against `reference`. A reference with no words scores 0
  /// against an empty hypothesis and 1 against anything else.
  static func wordErrorRate(reference: String, hypothesis: String) -> Double {
    let (errors, words) = wordErrors(reference: reference, hypothesis: hypothesis)
    guard words > 0 else { return errors == 0 ? 0 : 1 }
    return Double(errors) / Double(words)
  }

  /// Each token of `text` with its place in it, in UTF-16 units.
  static func tokenRanges(_ text: String) -> [(token: String, range: NSRange)] {
    let string = text as NSString
    return tokenPattern.matches(in: text, range: NSRange(location: 0, length: string.length))
      .map { (string.substring(with: $0.range), $0.range) }
  }

  /// How many of `text`'s leading tokens best match all of `pattern`: the prefix of `text`
  /// with the fewest word errors against it, and the longest such prefix on a tie, so a
  /// changed last word counts as changed rather than deleted.
  ///
  /// This finds where pasted text ends inside a field the user has typed on after it.
  static func bestPrefixLength(of text: [String], matching pattern: [String]) -> Int {
    guard !pattern.isEmpty, !text.isEmpty else { return 0 }
    // Distance from the whole pattern to each prefix of `text`.
    var previous = Array(0...text.count)
    var current = [Int](repeating: 0, count: text.count + 1)
    for i in 1...pattern.count {
      current[0] = i
      for j in 1...text.count {
        let substitution = previous[j - 1] + (pattern[i - 1] == text[j - 1] ? 0 : 1)
        current[j] = min(substitution, previous[j] + 1, current[j - 1] + 1)
      }
      swap(&previous, &current)
    }
    var best = 0
    for length in 1...text.count where previous[length] <= previous[best] {
      best = length
    }
    return best
  }
}
