import Foundation

/// Works out what the user did to text Echo pasted, from the text field's value just after
/// the paste and its value later. Only the pasted text is followed: what stands around it
/// is used to find it again and is never kept.
enum EditExtraction {
  /// The text on either side of pasted text, used to find its place again.
  struct Anchor: Equatable {
    /// The text just before the pasted text. Shorter than `anchorLength` only when the
    /// field starts there.
    let before: String
    /// The text just after it. Shorter than `anchorLength` only when the field ends there.
    let after: String
  }

  static let anchorLength = 48
  /// Longer pastes are not followed: comparing them word by word costs too much.
  static let maxPastedTokens = 1_500
  /// Past this share of changed words the user has replaced the text, not corrected it.
  static let maxEditRate = 0.5

  /// Finds `pasted` in `fieldValue`. `cursor` is the insertion point after the paste, in
  /// UTF-16 units; the copy ending there is used when there is one, otherwise the last copy.
  static func anchor(pasted: String, in fieldValue: String, cursor: Int? = nil) -> Anchor? {
    let field = fieldValue as NSString
    let pastedLength = (pasted as NSString).length
    guard pastedLength > 0, pastedLength <= field.length else { return nil }

    var found = NSRange(location: NSNotFound, length: 0)
    if let cursor, cursor >= pastedLength, cursor <= field.length {
      let atCursor = NSRange(location: cursor - pastedLength, length: pastedLength)
      if field.substring(with: atCursor) == pasted { found = atCursor }
    }
    if found.location == NSNotFound {
      found = field.range(of: pasted, options: .backwards)
    }
    guard found.location != NSNotFound else { return nil }

    let beforeLength = min(anchorLength, found.location)
    let before = wholeCharacters(
      NSRange(location: found.location - beforeLength, length: beforeLength), in: field,
      keeping: .end)
    let afterStart = found.location + found.length
    let after = wholeCharacters(
      NSRange(location: afterStart, length: min(anchorLength, field.length - afterStart)),
      in: field, keeping: .start)
    return Anchor(before: before, after: after)
  }

  /// The text now standing where `pasted` was, or nil when its place cannot be found.
  static func currentText(pasted: String, anchor: Anchor, in fieldValue: String) -> String? {
    let field = fieldValue as NSString
    guard let start = startOffset(anchor: anchor, in: field) else { return nil }

    let end: Int
    if let anchored = endOffset(anchor: anchor, in: field, from: start) {
      end = anchored
    } else {
      // The text after the paste has gone or changed: the user typed on, or the paste was at
      // the end of the field. Take as much of what follows as still reads like the paste.
      let pastedTokens = TextScoring.tokens(pasted)
      guard !pastedTokens.isEmpty, pastedTokens.count <= maxPastedTokens else { return nil }
      let window = min(field.length - start, (pasted as NSString).length * 2 + 400)
      let tail = field.substring(with: NSRange(location: start, length: window))
      let tailTokens = TextScoring.tokenRanges(tail)
      let kept = TextScoring.bestPrefixLength(
        of: tailTokens.map(\.token), matching: pastedTokens)
      guard kept > 0 else { return "" }
      end = start + NSMaxRange(tailTokens[kept - 1].range)
    }

    guard end >= start else { return nil }
    return field.substring(with: NSRange(location: start, length: end - start))
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Whether `current` is the pasted text unchanged or a correction of it. Nil when it is
  /// neither: emptied, replaced, or mostly rewritten.
  static func outcome(pasted: String, current: String) -> (outcome: EditOutcome, finalText: String?)? {
    let trimmed = current.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    if collapseWhitespace(pasted) == collapseWhitespace(trimmed) {
      return (.unedited, nil)
    }
    guard TextScoring.wordErrorRate(reference: pasted, hypothesis: trimmed) <= maxEditRate else {
      return nil
    }
    return (.edited, trimmed)
  }

  // MARK: - Private

  private enum Side { case start, end }

  /// `range` as text, moved inwards where it would cut a character (an emoji, say) in half.
  /// `keeping` names the end of the range that must stay where it is.
  private static func wholeCharacters(
    _ range: NSRange, in string: NSString, keeping side: Side
  ) -> String {
    guard range.length > 0 else { return "" }
    let whole = string.rangeOfComposedCharacterSequences(for: range)
    guard whole != range else { return string.substring(with: range) }
    var trimmed = range
    switch side {
    case .end:
      // Starts mid-character: step past it.
      let first = string.rangeOfComposedCharacterSequence(at: range.location)
      let skip = NSMaxRange(first) - range.location
      trimmed = NSRange(location: range.location + skip, length: max(0, range.length - skip))
    case .start:
      // Ends mid-character: stop before it.
      let last = string.rangeOfComposedCharacterSequence(at: NSMaxRange(range) - 1)
      trimmed = NSRange(location: range.location, length: max(0, last.location - range.location))
    }
    return trimmed.length > 0 ? string.substring(with: trimmed) : ""
  }

  private static func startOffset(anchor: Anchor, in field: NSString) -> Int? {
    let before = anchor.before as NSString
    if before.length == 0 { return 0 }
    // A short anchor is everything that was before the paste, so the field must start with it.
    if before.length < anchorLength {
      return field.hasPrefix(anchor.before) ? before.length : nil
    }
    let found = field.range(of: anchor.before)
    return found.location == NSNotFound ? nil : NSMaxRange(found)
  }

  private static func endOffset(anchor: Anchor, in field: NSString, from start: Int) -> Int? {
    let after = anchor.after as NSString
    guard after.length > 0 else { return nil }
    // A short anchor is everything that was after the paste, so the field must end with it.
    if after.length < anchorLength {
      let end = field.length - after.length
      return end >= start && field.hasSuffix(anchor.after) ? end : nil
    }
    let found = field.range(
      of: anchor.after, range: NSRange(location: start, length: field.length - start))
    return found.location == NSNotFound ? nil : found.location
  }

  private static func collapseWhitespace(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }
}
