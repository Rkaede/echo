import Combine
import Foundation

@MainActor
class TranscriptionViewModel: ObservableObject {
  private let settingsManager: SettingsManager
  private let appState: AppState
  private let transcriptionService: TranscriptionService

  private var cancellables = Set<AnyCancellable>()
  private lazy var fnCoordinator = FnRecordingCoordinator(
    start: { [weak self] in await self?.startRecordingOnly() },
    stop: { [weak self] in await self?.stopRecordingOnly() },
    cancel: { [weak self] in
      guard let self, [.recording, .confirmingCancel].contains(self.appState.status) else { return }
      _ = await self.transcriptionService.cancelRecording()
    },
    setToggleMode: { [weak self] in
      guard let self, [.initiatingRecording, .recording].contains(self.appState.status) else { return }
      self.appState.setRecordingMode(.toggle)
    }
  )

  /// When the shortcut that will start or stop the recording was seen, kept until the start
  /// or stop runs: a stop pressed while the mic is still starting runs only afterwards, but
  /// its wait is measured from the key.
  private var pendingStartUptime: TimeInterval?
  private var pendingStopUptime: TimeInterval?

  /// - Parameter keyTime: when the event tap saw the key (`MonotonicClock`).
  func handleFnAction(_ action: FnRecordingGesture.Action, keyTime: TimeInterval? = nil) {
    if appState.status == .confirmingCancel { appState.returnFromConfirmation() }
    noteTrigger(action, keyTime: keyTime)
    fnCoordinator.handle(action)
  }

  private func noteTrigger(_ action: FnRecordingGesture.Action?, keyTime: TimeInterval?) {
    switch action {
    case .start:
      pendingStartUptime = keyTime
      pendingStopUptime = nil
    case .stop:
      // The first stop is the one the user waits from.
      if pendingStopUptime == nil { pendingStopUptime = keyTime }
    case .latch, nil:
      break
    }
  }

  var canStartFnRecording: Bool { fnCoordinator.canStart }

  func handleProfileRecordingShortcut(
    keyTime: TimeInterval? = nil, activateProfile: () -> Void
  ) -> FnRecordingGesture.Action? {
    if appState.status == .confirmingCancel { appState.returnFromConfirmation() }
    // Noted before toggling: a start or stop it triggers runs in a task that reads it.
    let previousStart = pendingStartUptime, previousStop = pendingStopUptime
    pendingStartUptime = keyTime
    if pendingStopUptime == nil { pendingStopUptime = keyTime }
    let action = fnCoordinator.toggle(status: appState.status, beforeStart: activateProfile) {
      [weak self] in
      await self?.startRecording(mode: .toggle)
    }
    switch action {
    case .start: pendingStopUptime = nil
    case .stop: pendingStartUptime = previousStart
    default:
      pendingStartUptime = previousStart
      pendingStopUptime = previousStop
    }
    return action
  }

  init(appState: AppState, settingsManager: SettingsManager, transcriptionService: TranscriptionService? = nil) {
    self.appState = appState
    self.settingsManager = settingsManager
    self.transcriptionService = transcriptionService ?? TranscriptionService(appState: appState)
  }

  convenience init(appState: AppState, transcriptionService: TranscriptionService? = nil) {
    self.init(appState: appState, settingsManager: SettingsManager.shared, transcriptionService: transcriptionService)
  }

  /// Either key is enough to record: Groq for Whisper, OpenRouter for MAI-Transcribe-2.
  var hasAPIKey: Bool {
    settingsManager.hasAPIKey || settingsManager.hasOpenRouterAPIKey
  }

  var apiKey: String {
    get { settingsManager.apiKey }
    set { settingsManager.apiKey = newValue }
  }

  func saveAPIKey() {
    // This now happens automatically through the settings manager
  }

  func toggleRecording() async {
    print("TranscriptionViewModel: toggleRecording called, current status: \(appState.status)")
    switch appState.status {
    case .idle, .error, .inserted, .cancelled, .noSpeechDetected:
      print("TranscriptionViewModel: Starting recording from \(appState.status) state")
      await startRecording()
    case .recording:
      print("TranscriptionViewModel: Stopping recording")
      await stopRecording()
    case .initiatingRecording, .processing, .postProcessing, .confirmingCancel:
      print("TranscriptionViewModel: Ignoring toggle, currently in \(appState.status) state")
      break
    }
    print("TranscriptionViewModel: toggleRecording completed")
  }
  
  func startRecordingOnly() async {
    // Allow immediate restart from transient completion states.
    switch appState.status {
    case .idle, .error, .inserted, .cancelled, .noSpeechDetected:
      await startRecording(mode: .pushToTalk, pickProfile: true)
    case .recording, .initiatingRecording, .processing, .postProcessing, .confirmingCancel:
      // Don't start if already recording or processing
      print("TranscriptionViewModel: Cannot start push-to-talk recording - already in \(appState.status) state")
      break
    }
  }
  
  func stopRecordingOnly() async {
    // Only stop recording if we're currently recording
    switch appState.status {
    case .recording:
      await stopRecording()
    case .idle, .error, .initiatingRecording, .processing, .postProcessing, .inserted, .cancelled,
      .noSpeechDetected, .confirmingCancel:
      // Don't stop if not recording
      print("TranscriptionViewModel: Cannot stop push-to-talk recording - currently in \(appState.status) state")
      break
    }
  }
  
  func cancelRecording() async {
    if fnCoordinator.cancelDuringStartup() { return }
    // Only cancel if we're currently recording, processing, or confirming cancel
    switch appState.status {
    case .recording, .processing, .confirmingCancel:
      print("TranscriptionViewModel: Cancelling recording from \(appState.status) state")
      let result = await transcriptionService.cancelRecording()
      switch result {
      case .success:
        print("TranscriptionViewModel: Recording cancelled successfully")
      case .failure:
        print("TranscriptionViewModel: Failed to cancel recording")
      }
    case .idle, .error, .initiatingRecording, .postProcessing, .inserted, .cancelled,
      .noSpeechDetected:
      // Don't cancel if not in a cancellable state
      print("TranscriptionViewModel: Cannot cancel recording - currently in \(appState.status) state")
      break
    }
  }

  /// Transcribes the most recent recording whose transcription failed.
  func retryFailedRecording() async {
    _ = await transcriptionService.retryFailedRecording()
  }

  /// - Parameter pickProfile: true for fn, which is not tied to a profile, so Echo may pick
  ///   one from the screen. A profile's own shortcut always means that profile.
  private func startRecording(mode: RecordingMode = .toggle, pickProfile: Bool = false) async {
    let trigger = pendingStartUptime
    pendingStartUptime = nil
    let result = await transcriptionService.startRecording(
      mode: mode, pickProfile: pickProfile, triggerUptime: trigger
    ) { [weak self] in
      // Fn startup owns deferred stop/cancel intent until the service returns. Suppress
      // the sound even while the recording status still says the mic is ready.
      self?.fnCoordinator.hasPendingEndRequest == false
    }
    switch result {
    case .success:
      break // Service handles state updates
    case .failure:
      break // Service handles error reporting
    }
  }

  private func stopRecording() async {
    let trigger = pendingStopUptime
    pendingStopUptime = nil
    let result = await transcriptionService.stopRecordingAndTranscribe(triggerUptime: trigger)
    switch result {
    case .success:
      break // Service handles state updates
    case .failure:
      break // Service handles error reporting
    }
  }

  var statusText: String {
    switch appState.status {
    case .idle:
      return "Ready"
    case .initiatingRecording:
      return "Starting..."
    case .recording:
      return "Recording..."
    case .processing:
      return "Processing..."
    case .postProcessing:
      return "Post-processing..."
    case .inserted:
      return "Inserted"
    case .cancelled:
      return "Cancelled"
    case .noSpeechDetected:
      return "No speech detected"
    case .confirmingCancel:
      return "Are you sure? (Esc)"
    case .error:
      return "Error: \(appState.errorMessage)"
    }
  }

  var buttonTitle: String {
    switch appState.status {
    case .recording:
      return "Stop"
    case .processing:
      return "Processing..."
    case .cancelled:
      return "Cancelled"
    case .confirmingCancel:
      return "Confirming..."
    default:
      return "Record"
    }
  }

  var isButtonDisabled: Bool {
    switch appState.status {
    case .processing, .postProcessing, .initiatingRecording, .confirmingCancel:
      return true
    default:
      // Only check API key - microphone permission will be requested when needed
      return !hasAPIKey
    }
  }
}
