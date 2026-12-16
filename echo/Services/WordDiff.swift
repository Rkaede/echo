import Foundation

/// The words that changed between two versions of a text, for showing a correction in one line.
enum WordDiff {
  enum Change: Equatable { case same, removed, added, skipped }

  struct Part: Equatable {
    let change: Change
    var text: String
  }

  /// `old` and `new` as one run of text: what stayed, with the removed words followed by the words
  /// that took their place. Line breaks become spaces. A long unchanged stretch is cut to
  /// `context` words either side of a change, with a `skipped` part standing in for the rest.
  static func parts(old: String, new: String, context: Int = 8) -> [Part] {
    let oldWords = words(old)
    let newWords = words(new)
    var removed = Set<Int>()
    var added = Set<Int>()
    for change in newWords.map(\.token).difference(from: oldWords.map(\.token)) {
      switch change {
      case .remove(let offset, _, _): removed.insert(offset)
      case .insert(let offset, _, _): added.insert(offset)
      }
    }

    var runs: [(change: Change, words: [Word])] = []
    func append(_ word: Word, as change: Change) {
      if runs.last?.change == change {
        runs[runs.count - 1].words.append(word)
      } else {
        runs.append((change, [word]))
      }
    }
    var oldIndex = 0
    var newIndex = 0
    while oldIndex < oldWords.count || newIndex < newWords.count {
      if removed.contains(oldIndex) {
        append(oldWords[oldIndex], as: .removed)
        oldIndex += 1
      } else if added.contains(newIndex) {
        append(newWords[newIndex], as: .added)
        newIndex += 1
      } else {
        append(newWords[newIndex], as: .same)
        oldIndex += 1
        newIndex += 1
      }
    }

    var parts: [Part] = []
    for (index, run) in runs.enumerated() {
      guard run.change == .same else {
        parts.append(Part(change: run.change, text: joined(run.words)))
        continue
      }
      // Nothing changed before the first run or after the last, so they need context on one side.
      let leading = index == 0 ? 0 : context
      let trailing = index == runs.count - 1 ? 0 : context
      if run.words.count <= leading + trailing + 1 {
        parts.append(Part(change: .same, text: joined(run.words)))
        continue
      }
      if leading > 0 {
        parts.append(Part(change: .same, text: joined(run.words.prefix(leading))))
      }
      parts.append(Part(change: .skipped, text: leading > 0 ? " …" : "…"))
      if trailing > 0 {
        parts.append(Part(change: .same, text: joined(run.words.suffix(trailing))))
      }
    }
    return separated(parts)
  }

  // MARK: - Private

  private struct Word {
    let token: String
    let followsSpace: Bool
  }

  private static func words(_ text: String) -> [Word] {
    var end = 0
    return TextScoring.tokenRanges(text).map { token, range in
      defer { end = NSMaxRange(range) }
      return Word(token: token, followsSpace: range.location > end)
    }
  }

  private static func joined(_ words: some Sequence<Word>) -> String {
    words.map { $0.followsSpace ? " " + $0.token : $0.token }.joined()
  }

  /// Puts a space between words that would otherwise run together, as when the first word of a
  /// text is replaced.
  private static func separated(_ parts: [Part]) -> [Part] {
    var result: [Part] = []
    for var part in parts {
      if let last = result.last?.text.last, let first = part.text.first,
        last.isLetter || last.isNumber, first.isLetter || first.isNumber
      {
        part.text = " " + part.text
      }
      result.append(part)
    }
    return result
  }
}
