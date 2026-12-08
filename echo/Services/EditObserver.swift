import AppKit
import Foundation

/// Watches a text field for a while after Echo pastes into it, to see whether the user keeps
/// the text or corrects it. A correction is the best evidence there is of what the clean-up
/// should have produced, and `PromptTuner` learns from it.
///
/// Only the pasted text is followed and only its final form is kept, in the dictation's own
/// History row. Password fields are never read. When the field cannot be read (some apps
/// expose nothing through Accessibility) the dictation is simply left unmarked.
@MainActor
final class EditObserver {
  static let shared = EditObserver()

  /// How long the paste may take to land before the field is first read.
  nonisolated static let settleNanoseconds: UInt64 = 600_000_000
  nonisolated static let pollNanoseconds: UInt64 = 2_000_000_000
  /// The text is taken as final once it has stood unchanged this long.
  nonisolated static let quietPeriod: TimeInterval = 45
  nonisolated static let maxWatch: TimeInterval = 180
  /// A watch cut shorter than this (the next dictation started) has not seen enough to say
  /// the text was left alone.
  nonisolated static let minimumWatch: TimeInterval = 4

  private let historyManager = HistoryManager.shared
  private let loggerCategory = "EditObserver"
  private var task: Task<Void, Never>?

  /// Starts watching the focused field of `pid` for changes to `pasted`. A watch already
  /// running is ended first and its result saved: only the latest paste is followed.
  func observe(historyID: UUID, pasted: String, pid: pid_t, after save: Task<Bool, Never>) {
    stop()
    guard AccessibilityReader.isAllowed,
      !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    else { return }
    task = Task { [weak self] in
      guard let self else { return }
      let result = await Self.watch(pasted: pasted, pid: pid)
      guard let result else { return }
      log(
        "Pasted text was \(result.outcome.rawValue) after \(Int(result.watched)) s",
        category: self.loggerCategory, level: .info)
      self.historyManager.saveEditOutcome(
        id: historyID, outcome: result.outcome, finalText: result.finalText, after: save)
    }
  }

  /// Ends the current watch, keeping what it has seen so far. Called when a new recording
  /// starts: the user has moved on.
  func stop() {
    task?.cancel()
    task = nil
  }

  // MARK: - Watching

  private struct Result {
    let outcome: EditOutcome
    let finalText: String?
    let watched: TimeInterval
  }

  /// Follows the pasted text until it stops changing, the field goes away, or time runs out.
  /// Nil when the text could never be found in the field.
  private static func watch(pasted: String, pid: pid_t) async -> Result? {
    try? await Task.sleep(nanoseconds: settleNanoseconds)

    // The app may take a moment to insert the text, so look twice before giving up.
    var located: (element: AXUIElement, anchor: EditExtraction.Anchor)?
    for attempt in 0..<2 {
      if attempt > 0 { try? await Task.sleep(nanoseconds: settleNanoseconds) }
      located = await read { () -> (AXUIElement, EditExtraction.Anchor)? in
        guard let field = AccessibilityReader.focusedField(pid: pid), !field.isSecure,
          let value = field.value,
          let anchor = EditExtraction.anchor(pasted: pasted, in: value, cursor: field.cursor)
        else { return nil }
        return (field.element, anchor)
      }
      if located != nil { break }
    }
    guard let located else { return nil }

    let started = Date()
    var latest: (outcome: EditOutcome, finalText: String?) = (.unedited, nil)
    var latestText = pasted
    var lastChange = started

    // A cancelled watch still reports what it saw: the sleep returns early and the loop ends.
    while !Task.isCancelled {
      let now = Date()
      if now.timeIntervalSince(started) > maxWatch
        || now.timeIntervalSince(lastChange) > quietPeriod
      {
        break
      }
      try? await Task.sleep(nanoseconds: pollNanoseconds)

      let current = await read { () -> String? in
        let field = AccessibilityReader.field(located.element)
        guard !field.isSecure, let value = field.value else { return nil }
        return EditExtraction.currentText(pasted: pasted, anchor: located.anchor, in: value)
      }
      // The field was emptied (a message was sent) or the text's place is lost. What was
      // there a moment ago is the final text.
      guard let current, let outcome = EditExtraction.outcome(pasted: pasted, current: current)
      else { break }
      if current != latestText {
        latestText = current
        lastChange = Date()
      }
      latest = outcome
    }

    let watched = Date().timeIntervalSince(started)
    if latest.outcome == .unedited, watched < minimumWatch { return nil }
    return Result(outcome: latest.outcome, finalText: latest.finalText, watched: watched)
  }

  /// Runs an Accessibility read off the main thread: each call waits on the other app.
  private static func read<T>(_ work: @escaping () -> T?) async -> T? {
    await Task.detached(priority: .utility) { work() }.value
  }
}
