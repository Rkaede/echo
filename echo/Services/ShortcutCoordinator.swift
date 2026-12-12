import Combine
import Foundation

enum ProfileSwitchDirection {
  case next
  case previous
}

/// Turns global shortcuts into recording actions.
///
/// `GlobalShortcutMonitor` calls these handlers directly from its event tap. They used to be
/// relayed through @Published flags and `.onChange` modifiers on the Settings scene, which put
/// a SwiftUI update pass between every key press and the recording starting.
@MainActor
final class ShortcutCoordinator {
  private let appState: AppState
  private let viewModel: TranscriptionViewModel
  private let overlayController: OverlayPanelController
  private let shortcutMonitor: GlobalShortcutMonitor
  private let profilesService: ProfilesService
  private let notesModeService: NotesModeService
  private let draftSession: DraftSession
  private let settings: SettingsManager
  private var cancellables = Set<AnyCancellable>()

  init(
    appState: AppState,
    viewModel: TranscriptionViewModel,
    overlayController: OverlayPanelController,
    shortcutMonitor: GlobalShortcutMonitor,
    profilesService: ProfilesService,
    notesModeService: NotesModeService,
    draftSession: DraftSession,
    settings: SettingsManager
  ) {
    self.appState = appState
    self.viewModel = viewModel
    self.overlayController = overlayController
    self.shortcutMonitor = shortcutMonitor
    self.profilesService = profilesService
    self.notesModeService = notesModeService
    self.draftSession = draftSession
    self.settings = settings
  }

  func start() {
    shortcutMonitor.recordingStatus = { [weak self] in
      self?.appState.status ?? .idle
    }
    shortcutMonitor.canStartRecording = { [weak self] in
      self?.viewModel.canStartFnRecording ?? false
    }
    shortcutMonitor.onFnAction = { [weak self] action, keyTime in
      guard let self else { return }
      if action == .start {
        self.overlayController.noteShowRequested(keyTime: keyTime)
      }
      self.viewModel.handleFnAction(action, keyTime: keyTime)
    }
    shortcutMonitor.onProfileRecordingShortcut = { [weak self] profileID, keyTime in
      guard let self,
        self.profilesService.profiles.contains(where: { $0.id == profileID && $0.isEnabled })
      else { return }
      let action = self.viewModel.handleProfileRecordingShortcut(keyTime: keyTime) {
        self.profilesService.activateProfile(id: profileID)
        self.overlayController.noteShowRequested(keyTime: keyTime)
      }
      switch action {
      case .start: self.shortcutMonitor.latchFnRecording()
      case .stop: self.shortcutMonitor.resetFnGesture()
      default: break
      }
    }
    shortcutMonitor.onCancelRecording = { [weak self] in
      self?.handleCancelRecording()
    }
    shortcutMonitor.onToggleNotesMode = { [weak self] in
      self?.handleNotesModeToggle()
    }
    shortcutMonitor.onActivateNextProfile = { [weak self] in
      self?.handleProfileSwitch(direction: .next)
    }
    shortcutMonitor.onActivatePreviousProfile = { [weak self] in
      self?.handleProfileSwitch(direction: .previous)
    }
    shortcutMonitor.onDraftShortcut = { [weak self] in
      self?.handleDraftShortcut()
    }
    shortcutMonitor.onDismissDraft = { [weak self] in
      self?.draftSession.dismiss()
    }
    // `$phase` publishes from `willSet`, so the new value is passed in rather than read back
    draftSession.$phase
      .sink { [weak self] phase in
        self?.shortcutMonitor.setDraftShowing(phase != .hidden)
      }
      .store(in: &cancellables)
    // `$status` publishes from `willSet`, so the new value is passed in rather than read back
    appState.$status
      .sink { [weak self] status in
        self?.updateRecordingStateInGlobalShortcutMonitor(status: status)
        self?.updateRecordingStateInNotesMode(status: status)
      }
      .store(in: &cancellables)

    // The publisher immediately supplies existing bindings and republishes after
    // bootstrap, edits, deletion, enable/disable, and reset to defaults.
    profilesService.$profiles
      .sink { [weak self] profiles in
        self?.shortcutMonitor.loadProfileShortcuts(profiles)
      }
      .store(in: &cancellables)

    shortcutMonitor.loadNotesModeShortcut(settings.notesModeShortcut)
    shortcutMonitor.loadDraftShortcut(settings.activeDraftShortcut)
    shortcutMonitor.loadProfileNavigationShortcuts(
      previous: settings.previousProfileShortcut,
      next: settings.nextProfileShortcut
    )
  }

  // MARK: - Handlers

  private func handleNotesModeToggle() {
    print("ShortcutCoordinator: Notes mode shortcut triggered")
    notesModeService.toggle()
  }

  /// Writes a draft, or pastes the one showing. Ignored while a dictation is under way: a
  /// draft is steered by speaking, and the two must not fight over the paste.
  private func handleDraftShortcut() {
    switch appState.status {
    case .idle, .inserted, .cancelled, .noSpeechDetected, .error:
      draftSession.toggle()
    default:
      break
    }
  }

  private func handleCancelRecording() {
    Task {
      print("ShortcutCoordinator: Escape key pressed - checking cancellation logic")

      if appState.status == .initiatingRecording {
        shortcutMonitor.resetFnGesture()
        await viewModel.cancelRecording()
        return
      }
      switch (appState.recordingMode, appState.status) {
      case (.toggle, .recording), (.toggle, .processing):
        if appState.status == .confirmingCancel {
          print("ShortcutCoordinator: Second Escape press - confirming cancellation")
          await viewModel.cancelRecording()
        } else {
          print("ShortcutCoordinator: First Escape press in toggle mode - showing confirmation")
          appState.startConfirmingCancel()
        }
      case (.pushToTalk, _), (nil, _):
        print("ShortcutCoordinator: Direct cancellation for push-to-talk mode")
        await viewModel.cancelRecording()
      default:
        if appState.status == .confirmingCancel {
          print("ShortcutCoordinator: Confirming cancellation")
          await viewModel.cancelRecording()
        } else {
          print(
            "ShortcutCoordinator: Escape pressed but no applicable cancellation logic for mode: \(String(describing: appState.recordingMode)), status: \(appState.status)"
          )
        }
      }
    }
  }

  private func handleProfileSwitch(direction: ProfileSwitchDirection) {
    guard appState.status == .recording else { return }

    let previousProfile = profilesService.activeProfile

    switch direction {
    case .next:
      profilesService.activateNextProfile()
    case .previous:
      profilesService.activatePreviousProfile()
    }

    // Show profile switch feedback if profile changed
    if let newProfile = profilesService.activeProfile,
      newProfile.id != previousProfile?.id
    {
      appState.showProfileSwitch(newProfile)
    }
  }

  private func updateRecordingStateInNotesMode(status: RecordingStatus) {
    switch status {
    case .recording:
      notesModeService.setRecording(true)
    case .confirmingCancel:
      // Unchanged: the recording carries on unless the cancel is confirmed
      break
    default:
      notesModeService.setRecording(false)
    }
  }

  private func updateRecordingStateInGlobalShortcutMonitor(status: RecordingStatus) {
    let isRecording = status == .initiatingRecording || status == .recording
      || status == .processing || status == .confirmingCancel
    shortcutMonitor.setRecording(isRecording)
    if ![.initiatingRecording, .recording, .confirmingCancel].contains(status) {
      shortcutMonitor.resetFnGesture()
    }
  }
}
