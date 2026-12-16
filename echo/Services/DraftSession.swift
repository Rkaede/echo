import AppKit
import Foundation

/// Echo speaks first: the draft shortcut reads the conversation on screen and shows what the
/// user would most likely send. They take it (the shortcut again, or "yes"), change it by
/// saying how ("warmer", "say no instead"), or drop it (Esc, or "no").
///
/// Nothing is pasted until the user accepts, and nothing is ever sent for them.
@MainActor
final class DraftSession: ObservableObject {
  static let shared = DraftSession()

  enum Phase: Equatable {
    case hidden
    /// Reading the screen and writing the first draft.
    case drafting
    /// A draft is showing, waiting for the user.
    case ready
    /// Rewriting the draft the way the user asked.
    case revising
    /// A short message in place of a draft ("Nothing to reply to"). It closes by itself.
    case notice(String)
  }

  enum SteerResult: Equatable {
    case pasted, dismissed, revised
    case failed(String)
  }

  @Published private(set) var phase: Phase = .hidden
  @Published private(set) var text = ""

  /// How long a draft waits for the user before it closes.
  nonisolated static let idleTimeout: TimeInterval = 120
  nonisolated static let noticeDuration: TimeInterval = 2.5

  /// True while a draft is on screen or on its way: what is said next is about the draft.
  var takesSteer: Bool {
    switch phase {
    case .drafting, .ready, .revising: return true
    case .hidden, .notice: return false
    }
  }

  private let settings = SettingsManager.shared
  private let compose = ComposeService.shared
  private let pasteService = PasteService.shared
  private let historyManager = HistoryManager.shared
  private let soundManager = SoundManager.shared
  private let loggerCategory = "DraftSession"

  /// The History row the draft gets if it is accepted, so its cost is counted there.
  private var draftID = UUID()
  private var target: NSRunningApplication?
  private var context: ScreenContext?
  private var model = ""
  /// What the user said to change the draft, in order, for History.
  private var steers: [String] = []
  private var work: Task<Void, Never>?
  private var closeTask: Task<Void, Never>?
  private var activationObserver: NSObjectProtocol?

  // MARK: - The shortcut

  /// The draft shortcut: writes a draft, or pastes the one that is showing.
  func toggle() {
    switch phase {
    case .hidden:
      begin()
    case .ready:
      Task { await accept() }
    case .notice:
      dismiss()
    case .drafting, .revising:
      break
    }
  }

  /// Closes the draft without pasting it.
  func dismiss() {
    work?.cancel()
    work = nil
    closeTask?.cancel()
    closeTask = nil
    stopWatchingForAppSwitch()
    target = nil
    context = nil
    steers = []
    text = ""
    phase = .hidden
  }

  /// Applies what the user said while the draft was up.
  func steer(with spoken: String) async -> SteerResult {
    // A draft still being written is waited for, so there is something to change.
    await work?.value
    guard phase == .ready, let context else {
      return .failed("The draft is no longer showing")
    }
    switch DraftSteer.interpret(spoken) {
    case .accept:
      return await accept() ? .pasted : .failed("The draft could not be inserted")
    case .dismiss:
      dismiss()
      return .dismissed
    case .revise(let change):
      steers.append(change)
      phase = .revising
      closeTask?.cancel()
      do {
        let written = try await APICost.$currentHistoryID.withValue(draftID) {
          try await compose.revise(draft: text, steer: change, context: context)
        }
        // Dismissed while the model was working.
        guard phase == .revising else { return .dismissed }
        text = written.text
        model = written.model
        phase = .ready
        closeAfter(Self.idleTimeout)
        return .revised
      } catch {
        guard phase == .revising else { return .dismissed }
        phase = .ready
        closeAfter(Self.idleTimeout)
        log("Could not revise the draft: \(error)", category: loggerCategory, level: .warning)
        return .failed(error.localizedDescription)
      }
    }
  }

  // MARK: - Drafting

  private func begin() {
    guard let app = NSWorkspace.shared.frontmostApplication,
      app.processIdentifier != ProcessInfo.processInfo.processIdentifier
    else {
      show(notice: "Click into the app you are writing in first")
      return
    }
    target = app
    draftID = UUID()
    steers = []
    text = ""
    phase = .drafting
    watchForAppSwitch(from: app.processIdentifier)

    work = Task { [weak self] in
      guard let self else { return }
      let context = await ScreenContextService.capture(app: app)
      guard !Task.isCancelled, self.phase == .drafting else { return }
      guard let context, context.hasText else {
        self.show(notice: "Echo cannot read this window")
        return
      }
      self.context = context
      do {
        let written = try await APICost.$currentHistoryID.withValue(self.draftID) {
          try await self.compose.draft(context: context)
        }
        guard !Task.isCancelled, self.phase == .drafting else { return }
        guard let written else {
          self.show(notice: "Nothing to reply to")
          return
        }
        self.text = written.text
        self.model = written.model
        self.phase = .ready
        self.closeAfter(Self.idleTimeout)
      } catch {
        guard !Task.isCancelled, self.phase == .drafting else { return }
        log("Could not write a draft: \(error)", category: self.loggerCategory, level: .warning)
        self.show(notice: Self.message(for: error))
      }
    }
  }

  /// Pastes the draft into the app it was written for. Returns whether it was pasted.
  @discardableResult
  private func accept() async -> Bool {
    guard phase == .ready, let target else { return false }
    let draft = text
    let appName = target.localizedName
    let pid = target.processIdentifier
    closeTask?.cancel()

    let outcome = await pasteService.pasteToFocusedApp(
      draft, targetProcessIdentifier: pid, restoreClipboard: settings.restoreClipboard)
    switch outcome {
    case .posted:
      soundManager.playTranscriptionCompleteSound()
      record(draft: draft, appName: appName, pid: pid)
      dismiss()
      return true
    case .cancelled:
      dismiss()
      return false
    case .failed(let failure, let copied):
      if failure == .accessibilityPermission {
        pasteService.promptForAccessibilityPermission()
      }
      show(notice: copied ? "Could not insert. Press ⌘V" : "Could not insert the draft")
      return false
    }
  }

  /// Saves an accepted draft to History, where it counts as something the user wrote, and
  /// watches what they change in it.
  private func record(draft: String, appName: String?, pid: pid_t) {
    guard settings.enableHistory else { return }
    let entry = TranscriptionHistory(
      id: draftID,
      transcribedText: steers.joined(separator: "\n"),
      duration: 0,
      modelUsed: "",
      wordCount: draft.split(whereSeparator: \.isWhitespace).count,
      applicationContext: appName,
      postProcessedText: draft,
      postProcessingModel: model,
      kind: .draft)
    let save = historyManager.saveTranscription(entry)
    if settings.learnFromEdits {
      EditObserver.shared.observe(historyID: entry.id, pasted: draft, pid: pid, after: save)
    }
  }

  // MARK: - Closing

  private func show(notice: String) {
    work = nil
    text = ""
    phase = .notice(notice)
    closeAfter(Self.noticeDuration)
  }

  private func closeAfter(_ delay: TimeInterval) {
    closeTask?.cancel()
    closeTask = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
      guard !Task.isCancelled else { return }
      self?.dismiss()
    }
  }

  /// A draft belongs to the app it was written for. Moving to another app drops it.
  private func watchForAppSwitch(from pid: pid_t) {
    stopWatchingForAppSwitch()
    activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] notification in
      let activated =
        (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
        .processIdentifier
      guard activated != pid, activated != ProcessInfo.processInfo.processIdentifier else { return }
      MainActor.assumeIsolated { self?.dismiss() }
    }
  }

  private func stopWatchingForAppSwitch() {
    guard let activationObserver else { return }
    NSWorkspace.shared.notificationCenter.removeObserver(activationObserver)
    self.activationObserver = nil
  }

  private static func message(for error: Error) -> String {
    if case AssistantError.noAPIKey = error { return "Add an API key in Settings › Providers" }
    return "Could not write a draft"
  }
}
