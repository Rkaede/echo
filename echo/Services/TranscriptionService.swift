import AVFoundation
import AppKit
import Combine
import Foundation

@MainActor
class TranscriptionService: ObservableObject {
  private let settingsManager = SettingsManager.shared
  private let audioRecorder = AudioRecorder()
  private let apiClient = APIClient.shared
  private let profilesService = ProfilesService.shared
  private let postProcessor = PostProcessingService.shared
  private let failedRecordings = FailedRecordingStore.shared
  private let appState: AppState
  private let pasteService = PasteService.shared
  private let historyManager = HistoryManager.shared
  private let soundManager = SoundManager.shared
  private let notesModeService = NotesModeService.shared
  private let composeService = ComposeService.shared
  private let draftSession = DraftSession.shared
  private let agentService = AgentService.shared
  private let editObserver = EditObserver.shared
  private let loggerCategory = "TranscriptionService"

  private var isCancelled = false
  private var transcriptionTask: Task<TranscriptionServiceResult, Never>?
  private var transcriptionToken: UUID?

  private var recordingStartTime: Date?
  private var transcriptionStartTime: Date?

  /// What was on screen when the recording started, read while the user speaks.
  private var screenContextTask: Task<ScreenContext?, Never>?
  /// Picks the profile from the screen while the user speaks (`ProfileRouter`).
  private var routingTask: Task<Void, Never>?
  /// Set when a profile was picked for this dictation, to put the user's own choice back.
  private var routedProfile: (from: String, to: String)?

  /// The waits of the dictation being recorded, from the start shortcut on.
  private var latency: DictationLatency?
  /// The live transcription streaming the current recording, when its profile opts in.
  private var liveSession: LiveTranscriptionSession?
  private var liveProfileObserver: AnyCancellable?

  init(appState: AppState) {
    // The waveform reads mic levels straight from AudioLevelMeter, so nothing is forwarded
    // into AppState here.
    self.appState = appState
  }

  // MARK: - Public Interface

  nonisolated static func recordingStartSoundSettleDelayNanoseconds(
    inputIsWireless: Bool
  ) -> UInt64? {
    inputIsWireless ? 250_000_000 : nil
  }

  /// About one display frame. Starting the mic (~140ms) and cold-starting the playback engine
  /// for the start sound (70–150ms) both block the main thread, so each is preceded by a
  /// yield this long to let the overlay render the new status before the stall.
  nonisolated static let overlayRenderYieldNanoseconds: UInt64 = 16_000_000

  /// - Parameter pickProfile: the recording was started with fn rather than a profile's own
  ///   shortcut, so Echo may choose the profile from what is on screen.
  /// - Parameter triggerUptime: when the shortcut that started this was seen
  ///   (`MonotonicClock`), so start latency includes the hop to the main actor. Nil starts
  ///   the clock now.
  func startRecording(
    mode: RecordingMode = .toggle,
    pickProfile: Bool = false,
    triggerUptime: TimeInterval? = nil,
    shouldPlayStartSound: () -> Bool = { true }
  ) async -> TranscriptionServiceResult {
    log("------------------------------------------------------", category: loggerCategory, level: .info)
    log("startRecording called with mode: \(mode)", category: loggerCategory, level: .info)
    latency = DictationLatency(startTrigger: triggerUptime ?? MonotonicClock.now())
    endLiveSession(.abandoned("a new recording started"))

    // Cancel any in-flight transcription task from a previous session
    transcriptionTask?.cancel()
    transcriptionTask = nil
    transcriptionToken = nil

    // Reset cancellation flag for new recording
    isCancelled = false

    // Set recording mode in app state
    appState.setRecordingMode(mode)

    // Update status immediately so animation starts before any blocking work
    appState.updateStatus(.initiatingRecording)
    appState.transcriptionText = ""

    // The user has moved on from whatever was pasted last.
    editObserver.stop()
    beginReadingScreen(pickProfile: pickProfile)

    // Give the overlay a frame to render "Preparing mic..." before the blocking mic start
    try? await Task.sleep(nanoseconds: Self.overlayRenderYieldNanoseconds)

    // Ensure API key is loaded before starting recording
    log("Ensuring API key is loaded...", category: loggerCategory, level: .debug)
    settingsManager.ensureAPIKeyLoaded()

    // Check we have the key for the provider the active model runs on
    let transcriptionProvider = TranscriptionData.provider(for: activeTranscriptionModel)
    guard settingsManager.hasAPIKey(for: transcriptionProvider) else {
      log(
        "No \(transcriptionProvider.displayName) API key found! Please configure in Settings.",
        category: loggerCategory, level: .error)
      let error = TranscriptionError.noAPIKey(transcriptionProvider)
      appState.setError(error.localizedDescription)
      return .failure(error)
    }
    log("API key found, proceeding with recording...", category: loggerCategory, level: .debug)

    // Request microphone permission if needed
    log("Requesting microphone permission...", category: loggerCategory, level: .debug)
    let hasAudioPermission = await audioRecorder.requestPermission()
    log("Microphone permission result: \(hasAudioPermission)", category: loggerCategory, level: .info)

    guard hasAudioPermission else {
      log("No microphone permission, showing error", category: loggerCategory, level: .error)
      let error = TranscriptionError.noMicrophonePermission
      appState.setError(error.localizedDescription)
      return .failure(error)
    }

    do {
      log("Have permission, starting recording", category: loggerCategory, level: .info)

      // Start recording FIRST (before playing any sounds)
      // This configures the audio device for input mode
      recordingStartTime = Date()
      try await audioRecorder.startRecording()
      let inputIsWireless = markMicReady()

      // Update current input device in AppState
      appState.currentInputDevice = audioRecorder.getCurrentInputDevice()

      log("Recording started successfully", category: loggerCategory, level: .info)
      appState.updateStatus(.recording)
      beginLiveTranscription()

      // Bluetooth inputs need time to stabilize in input mode before the start sound
      // plays — playing too early triggers "reconfig pending" errors. Wired inputs
      // don't mode-switch, so they only wait a frame: enough for the overlay to show
      // "Speak now" before the playback engine's cold start blocks the main thread.
      let startSoundDelay = Self.recordingStartSoundSettleDelayNanoseconds(
        inputIsWireless: inputIsWireless
      ) ?? Self.overlayRenderYieldNanoseconds
      try? await Task.sleep(nanoseconds: startSoundDelay)

      // NOW play the start sound (if enabled), unless the recording was already stopped or
      // cancelled during the delay. The device is already in input mode, so playing a short
      // beep won't trigger another disruptive mode switch on Bluetooth devices
      if appState.status == .recording && shouldPlayStartSound() {
        soundManager.playRecordingStartSound()
      }

      return .success(())

    } catch {
      log("Failed to start recording: \(error)", category: loggerCategory, level: .error)

      // If we get an "already recording" error, try to clean up and reset
      if let recordingError = error as? RecordingError, recordingError == .alreadyRecording {
        log("Already recording error detected, attempting cleanup", category: loggerCategory, level: .warning)
        await audioRecorder.cancelRecording()
        appState.resetToIdle()

        // Try once more after cleanup
        do {
          log("Retrying recording after cleanup", category: loggerCategory, level: .info)
          recordingStartTime = Date()
          try await audioRecorder.startRecording()
          markMicReady()
          appState.currentInputDevice = audioRecorder.getCurrentInputDevice()
          appState.updateStatus(.recording)
          beginLiveTranscription()

          return .success(())
        } catch {
          log("Retry also failed: \(error)", category: loggerCategory, level: .error)
        }
      }

      let transcriptionError = TranscriptionError.recordingFailed(error)
      appState.setError(transcriptionError.localizedDescription)
      return .failure(transcriptionError)
    }
  }

  /// - Parameter triggerUptime: when the stop shortcut was seen (Fn released, or the second
  ///   press of a toggle), even if it arrived while the recording was still starting.
  func stopRecordingAndTranscribe(triggerUptime: TimeInterval? = nil) async
    -> TranscriptionServiceResult
  {
    latency?.stopTrigger = triggerUptime ?? MonotonicClock.now()
    let result = await stopAndTranscribe()
    // A profile picked from the screen applies to this dictation only.
    endRouting()
    screenContextTask = nil
    return result
  }

  private func stopAndTranscribe() async -> TranscriptionServiceResult {
    log("Stopping recording", category: loggerCategory, level: .info)
    // Capture the destination before stopping the mic or awaiting the network. Later
    // app switches must not send the transcript into an unrelated application.
    let targetApp = NSWorkspace.shared.frontmostApplication
    let recordingEndTime = Date()

    let recorderStopStart = MonotonicClock.now()
    let stoppedFileURL = await audioRecorder.stopRecording()
    latency?.record(.recorderStop, from: recorderStopStart, to: MonotonicClock.now())
    latency?.firstAudio = audioRecorder.firstAudioUptime
    guard let audioFileURL = stoppedFileURL else {
      log("Failed to stop recording", category: loggerCategory, level: .error)
      endLiveSession(.abandoned("the recording could not be stopped"))
      let error = TranscriptionError.recordingStopFailed
      appState.setError(error.localizedDescription)
      return .failure(error)
    }

    if isCancelled {
      log("Stop recording aborted due to cancellation", category: loggerCategory, level: .info)
      endLiveSession(.cancelled)
      audioRecorder.deleteRecording()
      return .success(())
    }

    // Calculate recording duration
    let recordingDuration = recordingStartTime.map { recordingEndTime.timeIntervalSince($0) } ?? 0

    // Decide whether this is worth uploading at all. Whisper invents stock phrases when
    // handed silence, so an accidental trigger would otherwise paste "Thank you." into
    // whatever app is focused.
    let signal = audioRecorder.recordingSignal(duration: recordingDuration)
    log(
      String(
        format: "Recording signal: peak %.1f dBFS, %ld voiced frames over %.2fs",
        signal.peakPowerDecibels, signal.voicedFrameCount, signal.duration
      ),
      category: loggerCategory,
      level: .info
    )

    if case .reject(let reason) = SpeechGate.preflightDecision(for: signal) {
      log(
        "Skipping transcription: \(reason.logDescription)",
        category: loggerCategory,
        level: .info
      )
      endLiveSession(.abandoned("no speech in the recording"))
      audioRecorder.deleteRecording()
      notesModeService.discardPendingScreenshot()
      appState.updateStatus(.noSpeechDetected)
      return .success(())
    }

    log("Recording stopped, file at: \(audioFileURL)", category: loggerCategory, level: .info)
    appState.updateStatus(.processing)

    // Capture the screen right away (concurrently with the upload) so the notes
    // screenshot reflects what was visible while dictating
    if notesModeService.isActive {
      Task {
        await self.notesModeService.captureScreenshotForNextEntry()
      }
    }

    // Get active application context
    let activeApp = targetApp?.localizedName
    let targetProcessIdentifier = targetApp?.processIdentifier
    log("Paste target: \(targetApp?.bundleIdentifier ?? "unknown"), PID: \(targetProcessIdentifier ?? -1)",
        category: loggerCategory, level: .info)

    // The profile decides the transcription model, so a pick still on its way is waited for.
    let routingStart = MonotonicClock.now()
    await finishRouting()
    latency?.record(.routing, from: routingStart, to: MonotonicClock.now())

    // The stream is used only if it went to the profile that is still active.
    let live = takeLiveSession()

    return await startPipeline(
      audioFileURL: audioFileURL, recordingDuration: recordingDuration, activeApp: activeApp,
      targetProcessIdentifier: targetProcessIdentifier, contextTask: screenContextTask,
      liveSession: live, latency: latency)
  }

  /// Transcribes the most recent failed recording again, using the active profile, and
  /// pastes into the frontmost app. The recording is deleted once it transcribes.
  func retryFailedRecording() async -> TranscriptionServiceResult {
    guard let audioFileURL = failedRecordings.latest else { return .success(()) }
    switch appState.status {
    case .idle, .inserted, .cancelled, .noSpeechDetected, .error:
      break
    default:
      log("Not retrying while busy (\(appState.status))", category: loggerCategory, level: .info)
      return .success(())
    }

    // As when recording starts: the keys are loaded lazily, and until they are, the fallback
    // to Whisper looks unavailable.
    settingsManager.ensureAPIKeyLoaded()
    let transcriptionProvider = TranscriptionData.provider(for: activeTranscriptionModel)
    guard settingsManager.hasAPIKey(for: transcriptionProvider) else {
      let error = TranscriptionError.noAPIKey(transcriptionProvider)
      appState.setError(error.localizedDescription)
      return .failure(error)
    }

    let duration =
      (try? AVAudioFile(forReading: audioFileURL)).map {
        Double($0.length) / $0.processingFormat.sampleRate
      } ?? 0
    let targetApp = NSWorkspace.shared.frontmostApplication
    log(
      "Retrying failed recording \(audioFileURL.lastPathComponent) (\(Int(duration)) s)",
      category: loggerCategory, level: .info)

    isCancelled = false
    // For two seconds after a cancel the overlay shows "cancelled", and that status ignores
    // every change but a fresh start. Clear it first, or the retry would run unseen.
    if appState.status == .cancelled {
      appState.updateStatus(.idle)
    }
    appState.updateStatus(.processing)
    return await startPipeline(
      audioFileURL: audioFileURL, recordingDuration: duration,
      activeApp: targetApp?.localizedName,
      targetProcessIdentifier: targetApp?.processIdentifier, retrying: true)
  }

  /// Runs the transcription pipeline as the current task, so a cancel or a newer recording
  /// supersedes it.
  private func startPipeline(
    audioFileURL: URL,
    recordingDuration: TimeInterval,
    activeApp: String?,
    targetProcessIdentifier: pid_t?,
    contextTask: Task<ScreenContext?, Never>? = nil,
    retrying: Bool = false,
    liveSession: LiveTranscriptionSession? = nil,
    latency: DictationLatency? = nil
  ) async -> TranscriptionServiceResult {
    let token = UUID()
    transcriptionToken = token

    transcriptionTask?.cancel()
    transcriptionTask = Task { [audioFileURL, recordingDuration, activeApp, token] in
      // The token is also the History row's id, so what each request costs lands on the row.
      await APICost.$currentHistoryID.withValue(token) {
        await self.runTranscriptionPipeline(
          audioFileURL: audioFileURL,
          recordingDuration: recordingDuration,
          activeApp: activeApp,
          targetProcessIdentifier: targetProcessIdentifier,
          contextTask: contextTask,
          token: token,
          retrying: retrying,
          liveSession: liveSession,
          latency: latency
        )
      }
    }

    let result = await transcriptionTask?.value ?? .success(())
    if transcriptionToken == token {
      transcriptionTask = nil
    }
    return result
  }

  func cancelRecording() async -> TranscriptionServiceResult {
    log("Cancelling recording", category: loggerCategory, level: .info)

    // Mark as cancelled to prevent completion of ongoing operations
    isCancelled = true
    // A cancelled dictation never falls back to an upload or pastes.
    endLiveSession(.cancelled)
    transcriptionToken = nil
    transcriptionTask?.cancel()
    transcriptionTask = nil

    switch appState.status {
    case .recording:
      // Cancel active recording
      await audioRecorder.cancelRecording()
      log("Active recording cancelled", category: loggerCategory, level: .info)

    case .processing:
      // For processing state, we can't cancel the API call, but we'll ignore the result
      log("Cannot cancel API transcription in progress, will ignore result", category: loggerCategory, level: .warning)

    case .confirmingCancel:
      // For confirming cancel, we need to check what the previous state was
      if let previousStatus = appState.previousStatusBeforeConfirmation {
        log(
          "Cancelling from confirmation, previous state was: \(previousStatus)",
          category: loggerCategory, level: .debug
        )
        if previousStatus == .recording {
          // We were recording, so cancel the recording
          await audioRecorder.cancelRecording()
          log("Cancelled active recording from confirmation", category: loggerCategory, level: .info)
        } else {
          // We were processing, just mark as cancelled
          log("Cancelled processing from confirmation", category: loggerCategory, level: .info)
        }
      } else {
        // Fallback: assume we were recording and try to cancel
        log("No previous status found, assuming recording state", category: loggerCategory, level: .warning)
        await audioRecorder.cancelRecording()
      }

    default:
      log("No active recording to cancel (status: \(appState.status))", category: loggerCategory, level: .debug)
    }

    // Update app state to cancelled
    appState.updateStatus(.cancelled)
    log("Recording cancelled", category: loggerCategory, level: .info)

    // A screenshot captured for this recording will never get a transcription
    notesModeService.discardPendingScreenshot()
    endRouting()
    screenContextTask = nil

    return .success(())
  }

  // MARK: - Latency and live transcription

  /// Notes that capture has started. Returns whether the input is wireless.
  @discardableResult
  private func markMicReady() -> Bool {
    let wireless = audioRecorder.isCurrentCaptureInputWireless()
    latency?.micReady = audioRecorder.captureStartedUptime ?? MonotonicClock.now()
    latency?.inputWireless = wireless
    if let ready = latency?.micReadyLatency {
      log(
        String(format: "Mic ready %.0f ms after the shortcut (%@)", ready * 1000, wireless ? "wireless" : "wired"),
        category: loggerCategory, level: .info)
    }
    return wireless
  }

  /// Starts streaming the recording when the active profile opts in and its key is present.
  /// Otherwise the recording is uploaded after it stops, as always.
  private func beginLiveTranscription() {
    guard let profile = profilesService.activeProfile,
      let config = profile.liveTranscriptionConfig
    else { return }
    // The profile is not settled while Echo is still picking one from the screen, and the
    // audio must not go to a destination the final profile did not choose.
    guard routingTask == nil else {
      log(
        "Live transcription skipped: the profile is being picked from the screen",
        category: loggerCategory, level: .info)
      return
    }
    guard let apiKey = settingsManager.liveTranscriptionKey(for: config.route) else {
      log(
        "Live transcription skipped: no \(config.route.label) key", category: loggerCategory,
        level: .warning)
      return
    }
    guard let url = audioRecorder.activeRecordingURL, let latency else { return }

    let session = LiveTranscriptionSession(
      config: config, recordingURL: url, recordingID: latency.sessionID,
      transport: URLSessionRealtimeTransport(request: config.request(apiKey: apiKey)),
      recordCost: CostRepository.record)
    liveSession = session
    Task { await session.start() }
    log(
      "Live transcription started: \(config.model.label) through \(config.route.label)",
      category: loggerCategory, level: .info)

    // A profile change mid-recording stops the stream at once; the recording is then
    // transcribed with whichever profile is active when it stops.
    let profileID = profile.id
    liveProfileObserver = profilesService.$activeProfile
      .dropFirst()
      .sink { [weak self] next in
        guard next?.id != profileID || next?.liveTranscriptionConfig != config else { return }
        self?.endLiveSession(.abandoned("the profile changed while recording"))
      }
  }

  /// Hands the live session to the pipeline, if it still matches the active profile.
  private func takeLiveSession() -> LiveTranscriptionSession? {
    liveProfileObserver = nil
    guard let session = liveSession else { return nil }
    liveSession = nil
    guard profilesService.activeProfile?.liveTranscriptionConfig == session.config else {
      Task { await session.cancel(.abandoned("the profile changed while recording")) }
      return nil
    }
    return session
  }

  /// Stops the live stream, if any. Nothing from it will be used.
  private func endLiveSession(_ reason: LiveTranscriptionSession.Failure) {
    liveProfileObserver = nil
    guard let session = liveSession else { return }
    liveSession = nil
    Task { await session.cancel(reason) }
  }

  /// The live transcript, or nil when the stream did not deliver one in time. Cancelling the
  /// pipeline cancels the stream.
  private func finishLive(_ session: LiveTranscriptionSession) async -> LiveTranscriptionSession.Outcome? {
    let result = await withTaskCancellationHandler {
      await session.finish()
    } onCancel: {
      Task { await session.cancel(.cancelled) }
    }
    switch result {
    case .success(let outcome):
      // Silence the stream heard nothing in, though the level meter heard speech: trust the
      // recording and upload it.
      guard !outcome.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        log("Live transcription returned no text; uploading the recording", category: loggerCategory, level: .warning)
        return nil
      }
      return outcome
    case .failure(let failure):
      if failure != .cancelled {
        log(
          "Live transcription failed (\(failure.logDescription)); uploading the recording",
          category: loggerCategory, level: .warning)
      }
      return nil
    }
  }

  /// Logs a dictation's latency and, with History on, stores it on its row.
  private func finishLatency(
    _ trace: DictationLatency?, historySave: (id: UUID, task: Task<Bool, Never>)?,
    recordStopToPaste: Bool
  ) {
    guard let trace else { return }
    log("Latency: \(trace.logDescription)", category: "Latency", level: .info)
    if let historySave, settingsManager.enableHistory {
      historyManager.saveLatency(
        id: historySave.id, latency: trace, recordStopToPaste: recordStopToPaste,
        after: historySave.task)
    }
  }

  // MARK: - Screen context and profile picking

  /// Starts reading the focused window when a feature that uses it is on, so the text is
  /// ready by the time the user stops speaking. Nothing is read otherwise.
  private func beginReadingScreen(pickProfile: Bool) {
    endRouting()
    screenContextTask = nil
    // Notes mode pastes nothing, and a draft on screen already has its context.
    guard !notesModeService.isActive, !draftSession.takesSteer else { return }

    let profiles = profilesService.profiles.filter(\.isEnabled)
    let picksProfile =
      pickProfile && settingsManager.autoPickProfile
      && profiles.contains {
        !$0.routingHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      }
    let readsScreen =
      picksProfile || settingsManager.agentsEnabled
      || profiles.contains {
        $0.mode == .compose || ($0.usesScreenContext && $0.postProcessingEnabled)
      }
    guard readsScreen else { return }

    let app = NSWorkspace.shared.frontmostApplication
    let contextTask = Task { await ScreenContextService.capture(app: app) }
    screenContextTask = contextTask
    guard picksProfile, let startProfileID = profilesService.activeProfile?.id else { return }

    routingTask = Task { [weak self] in
      guard let self, let context = await contextTask.value, !Task.isCancelled else { return }
      let picked = await ProfileRouter.pick(
        for: context, profiles: self.profilesService.profiles, settings: self.settingsManager)
      // A profile the user chose by hand while speaking stays.
      guard let picked, !Task.isCancelled, picked != startProfileID,
        self.profilesService.activeProfile?.id == startProfileID
      else { return }
      self.profilesService.activateProfile(id: picked)
      guard let profile = self.profilesService.activeProfile, profile.id == picked else { return }
      self.routedProfile = (startProfileID, picked)
      self.appState.showProfileSwitch(profile)
      log("Picked profile '\(profile.title)' from the screen", category: self.loggerCategory, level: .info)
    }
  }

  /// How long a recording waits, once stopped, for a profile pick that is still running.
  nonisolated static let routingGraceNanoseconds: UInt64 = 700_000_000

  /// Gives a profile pick a moment to finish, then stops waiting for it.
  private func finishRouting() async {
    guard let task = routingTask else { return }
    let deadline = Task {
      try? await Task.sleep(nanoseconds: Self.routingGraceNanoseconds)
      task.cancel()
    }
    await task.value
    deadline.cancel()
    routingTask = nil
  }

  /// Stops any profile pick and puts back the profile the user had, unless they have
  /// changed it themselves since.
  private func endRouting() {
    routingTask?.cancel()
    routingTask = nil
    guard let routed = routedProfile else { return }
    routedProfile = nil
    if profilesService.activeProfile?.id == routed.to {
      profilesService.activateProfile(id: routed.from)
    }
  }

  // MARK: - Draft steers and agents

  /// Applies what was said to the draft on screen.
  private func steerDraft(
    with spoken: String, shouldContinue: () -> Bool
  ) async -> TranscriptionServiceResult {
    if case .revise = DraftSteer.interpret(spoken) {
      appState.updateStatus(.postProcessing, label: "Redrafting")
    }
    let result = await draftSession.steer(with: spoken)
    guard shouldContinue() else { return .success(()) }
    switch result {
    case .pasted:
      appState.updateStatus(.inserted)
    case .revised, .dismissed:
      // The draft panel shows what happened.
      appState.finishQuietly()
    case .failed(let message):
      appState.setError(message, title: "Draft not changed")
    }
    return .success(())
  }

  /// Hands a spoken task to a background agent.
  private func startAgent(
    task: String, context: ScreenContext?, activeApp: String?, targetProcessIdentifier: pid_t?
  ) -> TranscriptionServiceResult {
    guard !task.isEmpty else {
      // The keyword on its own: nothing to do, and nothing is pasted.
      appState.updateStatus(.noSpeechDetected, label: "No task heard")
      return .success(())
    }
    do {
      try agentService.start(
        request: task, context: context, targetProcessIdentifier: targetProcessIdentifier,
        applicationName: activeApp)
      soundManager.playTranscriptionCompleteSound()
      appState.updateStatus(.inserted, label: "Agent started")
      return .success(())
    } catch {
      appState.setError(error.localizedDescription, title: "Agent not started")
      return .failure(.assistantFailed(error.localizedDescription))
    }
  }

  // MARK: - Private Methods

  private func runTranscriptionPipeline(
    audioFileURL: URL,
    recordingDuration: TimeInterval,
    activeApp: String?,
    targetProcessIdentifier: pid_t?,
    contextTask: Task<ScreenContext?, Never>? = nil,
    token: UUID,
    retrying: Bool = false,
    liveSession: LiveTranscriptionSession? = nil,
    latency: DictationLatency? = nil
  ) async -> TranscriptionServiceResult {
    let localToken = token
    // Retries are not timed: they have no shortcut, and would skew the figures.
    var trace = retrying ? nil : latency
    var historySave: (id: UUID, task: Task<Bool, Never>)?
    var stopToPasteCounts = false
    defer {
      finishLatency(trace, historySave: historySave, recordStopToPaste: stopToPasteCounts)
    }

    func shouldContinue(stage: String) -> Bool {
      if Task.isCancelled {
        log("Task cancelled during \(stage)", category: loggerCategory, level: .info)
        return false
      }
      if isCancelled {
        log("Cancelled flag set during \(stage)", category: loggerCategory, level: .info)
        return false
      }
      if transcriptionToken != localToken {
        log("Stale transcription task during \(stage)", category: loggerCategory, level: .info)
        return false
      }
      return true
    }

    // Ensure cleanup happens regardless of success or failure. A failed transcription keeps
    // a copy of the recording first (see the catch below); a retry's file belongs to
    // `failedRecordings`, which removes it once it transcribes.
    defer {
      if !retrying {
        audioRecorder.deleteRecording()
      }
    }

    // The model the profile asks for. `modelUsed` in history differs from it after a fallback.
    let requestedModel = activeTranscriptionModel

    do {
      if !shouldContinue(stage: "transcription start") {
        return .success(())
      }

      log("Starting transcription", category: loggerCategory, level: .info)
      transcriptionStartTime = Date()
      let uploadStartTime = Date()
      let transcriptionClockStart = MonotonicClock.now()

      // A live transcription, when one streamed this recording, is used if it delivers in
      // time; otherwise the recording is uploaded exactly as without it.
      var transcribed: (TranscriptionResultWithTiming, String)?
      var liveEditedText: String?
      if let liveSession {
        if let outcome = await finishLive(liveSession) {
          transcribed = (
            TranscriptionResultWithTiming(
              result: TranscriptionResult(
                text: outcome.text, language: nil, duration: recordingDuration, segments: nil),
              uploadTime: 0, downloadTime: 0, totalNetworkTime: outcome.stopToFinal),
            liveSession.config.historyModelID
          )
          liveEditedText = outcome.editedText
          trace?.path = .live
          trace?.record(.liveSocketReady, outcome.socketReady)
          trace?.record(.liveFirstPartial, outcome.firstPartial)
          trace?.record(.liveStopToFinal, outcome.stopToFinal)
        } else {
          trace?.path = .liveFallback
          // Cancelled while waiting: never fall back or paste.
          guard shouldContinue(stage: "live transcription") else { return .success(()) }
        }
      }
      if transcribed == nil {
        transcribed = try await transcribeRecording(
          audioFileURL: audioFileURL, model: requestedModel,
          recordingDuration: recordingDuration)
      }
      let (resultWithTiming, modelToUse) = transcribed!
      trace?.record(.transcription, from: transcriptionClockStart, to: MonotonicClock.now())
      trace?.record(http: resultWithTiming.httpTiming)

      if !shouldContinue(stage: "transcription response") {
        log(
          "Ignoring transcription result due to cancellation",
          category: loggerCategory,
          level: .warning
        )
        return .success(())
      }

      let transcriptionEndTime = Date()
      let totalTime = transcriptionEndTime.timeIntervalSince(transcriptionStartTime!)

      // Extract timing data
      let pureUploadTime = resultWithTiming.uploadTime
      let downloadTime = resultWithTiming.downloadTime
      let totalNetworkTime = resultWithTiming.totalNetworkTime

      // Legacy uploadTime calculation (for backward compatibility)
      let legacyUploadTime = transcriptionEndTime.timeIntervalSince(uploadStartTime)

      log(
        "Transcription completed: '\(resultWithTiming.result.text.prefix(50))...'",
        category: loggerCategory,
        level: .info
      )

      let transcribedText = resultWithTiming.result.text.trimmingCharacters(in: .whitespaces)

      // The energy gate cannot tell a quiet room from a noisy one, so give the model the
      // final say: if it flagged every segment as non-speech, the text is a hallucination.
      if case .reject(let reason) = SpeechGate.transcriptDecision(
        segments: resultWithTiming.result.segments
      ) {
        log(
          "Discarding transcription '\(transcribedText.prefix(40))': \(reason.logDescription)",
          category: loggerCategory,
          level: .info
        )
        appState.transcriptionText = ""
        notesModeService.discardPendingScreenshot()
        // A retried recording with no speech in it has nothing left to retry.
        if retrying {
          failedRecordings.remove(audioFileURL)
        }
        appState.updateStatus(.noSpeechDetected)
        return .success(())
      }

      appState.transcriptionText = transcribedText

      // What to do with the words: paste them, write from them, change the draft on screen,
      // or hand them to an agent.
      let profile = profilesService.activeProfile
      let route = DictationRoute.decide(
        transcript: transcribedText,
        notesModeActive: notesModeService.isActive,
        draftShowing: draftSession.takesSteer,
        agentKeyword: settingsManager.agentsEnabled ? settingsManager.agentKeyword : nil,
        profileMode: profile?.mode ?? .dictate)

      // What was on screen, for the routes that use it. It was read while the user spoke.
      let usesScreen: Bool
      switch route {
      case .agent, .compose:
        usesScreen = true
      case .dictate:
        usesScreen = profile?.usesScreenContext == true && profile?.postProcessingEnabled == true
      case .notes, .steer:
        usesScreen = false
      }
      let contextWaitStart = MonotonicClock.now()
      let screenContext = usesScreen ? await contextTask?.value : nil
      if usesScreen { trace?.record(.contextWait, from: contextWaitStart, to: MonotonicClock.now()) }
      let contextBlock = screenContext?.promptBlock()

      // Save successful transcription to history if enabled. The cleaned text is added to
      // the same row after post-processing.
      if let historyKind = route.historyKind, !transcribedText.isEmpty,
        settingsManager.enableHistory
      {
        log("Preparing to save transcription to history", category: loggerCategory, level: .debug)

        let historyEntryId = token

        // Save audio file if enabled and we have the recording file
        var audioFileReference: String? = nil
        if settingsManager.saveAudioWithHistory {
          let copyStart = MonotonicClock.now()
          audioFileReference = AudioStorageManager.shared.saveAudioFile(
            from: audioFileURL, transcriptionId: historyEntryId)
          trace?.record(.historyAudioCopy, from: copyStart, to: MonotonicClock.now())

          if audioFileReference != nil {
            log("Saved audio file for history entry", category: loggerCategory, level: .debug)
          } else {
            log(
              "Failed to save audio file, continuing without audio",
              category: loggerCategory,
              level: .warning
            )
          }
        }

        let historyEntry = TranscriptionHistory(
          id: historyEntryId,
          transcribedText: transcribedText,
          duration: recordingDuration,
          audioFileReference: audioFileReference,
          languageDetected: resultWithTiming.result.language,
          modelUsed: modelToUse,
          applicationContext: activeApp,
          uploadTime: legacyUploadTime,  // Legacy field for backward compatibility
          pureUploadTime: pureUploadTime,
          downloadTime: downloadTime,
          totalNetworkTime: totalNetworkTime,
          groqProcessingTime: totalTime - legacyUploadTime,  // Server processing time
          totalTranscriptionTime: totalTime,
          profileId: profile?.id,
          requestedModel: requestedModel,
          kind: historyKind,
          // Kept so prompt tuning can replay the clean-up exactly as it ran.
          screenContext: route == .dictate ? contextBlock : nil
        )

        historySave = (historyEntryId, historyManager.saveTranscription(historyEntry))
        log(
          "Called saveTranscription for '\(transcribedText.prefix(30))...'\(audioFileReference != nil ? " with audio" : "")",
          category: loggerCategory,
          level: .info
        )
      } else {
        log(
          "History save skipped - isEmpty: \(!transcribedText.isEmpty), enableHistory: \(settingsManager.enableHistory)",
          category: loggerCategory,
          level: .debug
        )
      }

      // A retried recording has transcribed (and been copied to history), so let it go.
      if retrying {
        failedRecordings.remove(audioFileURL)
      }

      if !shouldContinue(stage: "pre post-processing") {
        log("Skipping post-processing due to cancellation", category: loggerCategory, level: .warning)
        return .success(())
      }

      var finalText = transcribedText

      switch route {
      case .steer:
        return await steerDraft(with: transcribedText) { shouldContinue(stage: "draft steer") }

      case .agent(let task):
        return startAgent(
          task: task, context: screenContext, activeApp: activeApp,
          targetProcessIdentifier: targetProcessIdentifier)

      case .compose:
        // The words are an instruction. Echo writes what they ask for and pastes that.
        appState.updateStatus(.postProcessing, label: "Writing")
        let writingStart = Date()
        do {
          let written = try await composeService.write(
            instruction: transcribedText, context: screenContext,
            extraInstructions: profile?.composeInstructions ?? "",
            model: profile?.writingModel ?? "")
          guard shouldContinue(stage: "writing") else { return .success(()) }
          finalText = written.text
          appState.transcriptionText = written.text
          if let historySave {
            historyManager.savePostProcessing(
              id: historySave.id, text: written.text, model: written.model,
              duration: Date().timeIntervalSince(writingStart), after: historySave.task)
          }
        } catch {
          guard !(error is CancellationError), shouldContinue(stage: "writing failure") else {
            return .success(())
          }
          log("Writing failed: \(error)", category: loggerCategory, level: .warning)
          // Pasting the instruction itself ("tell her Thursday works") would be worse than
          // pasting nothing.
          appState.setError(
            "Echo could not write that: \(error.localizedDescription)",
            recoveryHint: "Nothing was inserted", title: "Writing failed")
          return .failure(.assistantFailed(error.localizedDescription))
        }

      case .notes, .dictate:
        if let liveEditedText, !liveEditedText.isEmpty {
          // ElevenLabs already tidied the text, so it is not cleaned up a second time. The
          // text as heard stays in History.
          finalText = liveEditedText
          appState.transcriptionText = liveEditedText
          if let historySave {
            historyManager.savePostProcessing(
              id: historySave.id, text: liveEditedText,
              model: LiveTranscriptionConfig.nativeEditingModelID, duration: 0,
              after: historySave.task)
          }
        } else if let profile, profile.postProcessingEnabled, !transcribedText.isEmpty {
          appState.updateStatus(.postProcessing)
          let ppModel = PostProcessingModelOption.resolve(
            profile.postProcessingModel,
            hasGroqKey: settingsManager.hasAPIKey(for: .groq),
            hasOpenRouterKey: settingsManager.hasAPIKey(for: .openRouter)
          ).value
          let cleanupStart = Date()
          let cleanupClockStart = MonotonicClock.now()
          // Failed attempts count too: the user waited for them.
          defer { trace?.record(.cleanup, from: cleanupClockStart, to: MonotonicClock.now()) }
          do {
            let processed = try await postProcessor.processText(
              transcribedText, promptTemplate: profile.postProcessingPrompt,
              postProcessingModel: ppModel, context: contextBlock, purpose: .cleanup)
            if shouldContinue(stage: "post-processing") {
              finalText = processed
              appState.transcriptionText = processed
              if let historySave {
                historyManager.savePostProcessing(
                  id: historySave.id, text: processed, model: ppModel,
                  duration: Date().timeIntervalSince(cleanupStart), after: historySave.task)
              }
            }
          } catch {
            log("Post-processing failed: \(error)", category: loggerCategory, level: .warning)
            // Fall back to raw text; proceed without blocking. Statistics counts the failure,
            // unless the dictation was cancelled.
            if let historySave, !(error is CancellationError), shouldContinue(stage: "post-processing failure") {
              historyManager.savePostProcessing(
                id: historySave.id, text: nil, model: ppModel,
                duration: Date().timeIntervalSince(cleanupStart), after: historySave.task)
            }
          }
        }
      }

      if !shouldContinue(stage: "auto-paste") {
        log("Skipping auto-paste due to cancellation", category: loggerCategory, level: .warning)
        return .success(())
      }

      // In notes mode the text goes into the note instead of the focused app
      if !finalText.isEmpty {
        if notesModeService.isActive {
          notesModeService.addTranscription(finalText)
          soundManager.playTranscriptionCompleteSound()
        } else {
          let outcome = await pasteService.pasteToFocusedApp(
            finalText, targetProcessIdentifier: targetProcessIdentifier,
            restoreClipboard: settingsManager.restoreClipboard)
          let pasteTiming = pasteService.lastTiming
          trace?.record(.pasteRestoreWait, pasteTiming.restoreWait)
          trace?.record(.pasteModifierWait, pasteTiming.modifierWait)
          trace?.record(.paste, pasteTiming.total)
          trace?.pastePosted = pasteTiming.postedAt
          guard shouldContinue(stage: "paste result") else { return .success(()) }
          switch outcome {
          case .posted:
            // Only dictations count towards stop-to-paste: written text waits for a writer.
            stopToPasteCounts = route == .dictate
            soundManager.playTranscriptionCompleteSound()
            // See whether the user keeps the text or corrects it (`EditObserver`).
            if settingsManager.learnFromEdits, let historySave, let targetProcessIdentifier {
              editObserver.observe(
                historyID: historySave.id, pasted: finalText, pid: targetProcessIdentifier,
                after: historySave.task)
            }
          case .cancelled:
            return .success(())
          case .failed(let failure, let copied):
            if failure == .accessibilityPermission {
              pasteService.promptForAccessibilityPermission()
            }
            let message = failure.errorMessage(
              copiedToClipboard: copied, historyEnabled: settingsManager.enableHistory)
            let error = TranscriptionError.autoPasteFailed(message)
            appState.setError(message, recoveryHint: failure.recoveryHint(
              copiedToClipboard: copied, historyEnabled: settingsManager.enableHistory))
            return .failure(error)
          }
        }
      } else {
        log("No text to paste (empty result)", category: loggerCategory, level: .warning)
      }

      if !shouldContinue(stage: "completion") {
        log("Skipping completion status due to cancellation", category: loggerCategory, level: .warning)
        return .success(())
      }

      appState.updateStatus(.inserted)
      log("Transcription workflow completed", category: loggerCategory, level: .info)
      log("------------------------------------------------------", category: loggerCategory, level: .info)

      return .success(())

    } catch {
      if error is CancellationError || (error as? URLError)?.code == .cancelled {
        log("Transcription task cancelled", category: loggerCategory, level: .info)
        return .success(())
      }

      if !shouldContinue(stage: "error handling") {
        return .success(())
      }

      log("Transcription failed: \(error)", category: loggerCategory, level: .error)
      let transcriptionError = TranscriptionError.transcriptionFailed(error)
      // Statistics counts failures per model. The row has no text, so History leaves it out.
      if settingsManager.enableHistory {
        let failedID = token
        historySave = (failedID, historyManager.saveTranscription(
          TranscriptionHistory(
            id: failedID,
            transcribedText: "",
            duration: recordingDuration,
            modelUsed: requestedModel,
            wordCount: 0,
            applicationContext: activeApp,
            totalTranscriptionTime: transcriptionStartTime.map { Date().timeIntervalSince($0) } ?? 0,
            didFail: true,
            errorMessage: error.localizedDescription,
            profileId: profilesService.activeProfile?.id,
            requestedModel: requestedModel)))
      }
      // Keep the recording so it can be retried; a long dictation is too costly to lose.
      if retrying || failedRecordings.save(audioFileURL) != nil {
        let guidance = Self.failureGuidance(for: error)
        appState.setError(
          transcriptionError.localizedDescription + " The recording was kept.",
          recoveryHint: guidance.hint, title: guidance.title)
      } else {
        appState.setError(transcriptionError.localizedDescription)
      }
      return .failure(transcriptionError)
    }
  }
}

// MARK: - Result Types

enum TranscriptionServiceResult {
  case success(Void)
  case failure(TranscriptionError)
}

extension TranscriptionService {
  /// The transcription model for the active profile, or the legacy global setting.
  var activeTranscriptionModel: String {
    profilesService.activeProfile?.transcriptionModel ?? settingsManager.selectedModel
  }

  /// What the overlay says when a transcription fails and its recording is kept. Retrying
  /// cannot help while the provider rejects the API key (HTTP 401 or 403), so that points to
  /// where the key is fixed; the recording is still there to retry afterwards. The overlay
  /// has about 134 pt for the hint, on one line: a longer one is cut off.
  nonisolated static func failureGuidance(for error: Error) -> (title: String, hint: String) {
    if case APIError.httpError(let statusCode, _) = error, statusCode == 401 || statusCode == 403 {
      return ("API key rejected", "Check Settings › Providers")
    }
    return ("Transcription failed", "Retry from the Echo menu")
  }

  /// How long to wait for an OpenRouter transcription before falling back to Groq Whisper.
  /// MAI-Transcribe-2's median was 0.8 s in Echo's benchmark, but about one request in 80
  /// took over 15 s. Longer recordings take a little longer to transcribe. It is applied as
  /// the request's idle timeout, so a long upload that is still sending does not trip it.
  nonisolated static func fallbackTimeout(forRecordingDuration duration: TimeInterval)
    -> TimeInterval
  {
    4 + max(0, duration) / 30
  }

  /// Transcribes a recording of any length. One over `LongRecordingSplitter.maxPartSeconds`
  /// is cut into parts at pauses, which are transcribed a few at a time and joined.
  func transcribeRecording(
    audioFileURL: URL, model: String, recordingDuration: TimeInterval
  ) async throws -> (TranscriptionResultWithTiming, String) {
    var parts: [LongRecordingSplitter.Part] = []
    if recordingDuration > LongRecordingSplitter.maxPartSeconds {
      // The parts go in the temp folder even when a kept failed recording is retried: beside
      // it they would count as failed recordings themselves, and a crash would leave them.
      parts = try await Task.detached(priority: .userInitiated) {
        try LongRecordingSplitter.split(audioFileURL, into: TempFileManager.directory)
      }.value
    }
    guard parts.count > 1 else {
      return try await transcribe(
        audioFileURL: audioFileURL, model: model, recordingDuration: recordingDuration)
    }
    defer {
      for part in parts { try? FileManager.default.removeItem(at: part.url) }
    }
    log(
      "Transcribing a \(Int(recordingDuration)) s recording in \(parts.count) parts",
      category: loggerCategory, level: .info)

    // A few parts at a time: each waits for a slot before starting.
    let maxConcurrent = 3
    let results = try await withThrowingTaskGroup(
      of: (Int, TranscriptionResultWithTiming, String).self
    ) { group in
      var results = [(TranscriptionResultWithTiming, String)?](repeating: nil, count: parts.count)
      for (index, part) in parts.enumerated() {
        if index >= maxConcurrent, let (done, result, used) = try await group.next() {
          results[done] = (result, used)
        }
        group.addTask {
          let (result, used) = try await self.transcribe(
            audioFileURL: part.url, model: model, recordingDuration: part.duration)
          return (index, result, used)
        }
      }
      for try await (done, result, used) in group {
        results[done] = (result, used)
      }
      return results.compactMap { $0 }
    }

    return Self.combine(
      results.map(\.0), models: results.map(\.1), partDurations: parts.map(\.duration))
  }

  /// Joins the results for consecutive parts of one recording. A part the speech gate
  /// rejects (all silence, where Whisper invents text) adds no text, but its segments are
  /// kept, so a recording that is silent throughout is still rejected as a whole.
  ///
  /// OpenRouter responses carry no segments. If such a part gave text, the joined result has
  /// no segments either: the segments of another part (one that fell back to Whisper on Groq
  /// and was silent, say) must not get the whole recording rejected.
  nonisolated static func combine(
    _ parts: [TranscriptionResultWithTiming], models: [String], partDurations: [TimeInterval]
  ) -> (TranscriptionResultWithTiming, String) {
    var texts: [String] = []
    var segments: [TranscriptionResult.Segment] = []
    var hasTextWithoutSegments = false
    var offset: TimeInterval = 0
    for (part, duration) in zip(parts, partDurations) {
      if case .transcribe = SpeechGate.transcriptDecision(segments: part.result.segments) {
        let text = part.result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
          texts.append(text)
          if (part.result.segments ?? []).isEmpty { hasTextWithoutSegments = true }
        }
      }
      for segment in part.result.segments ?? [] {
        segments.append(
          TranscriptionResult.Segment(
            id: segments.count, start: segment.start + offset, end: segment.end + offset,
            text: segment.text, averageLogProbability: segment.averageLogProbability,
            noSpeechProbability: segment.noSpeechProbability,
            compressionRatio: segment.compressionRatio))
      }
      offset += duration
    }

    var modelsUsed: [String] = []
    for model in models where !modelsUsed.contains(model) { modelsUsed.append(model) }

    let result = TranscriptionResult(
      text: texts.joined(separator: " "), language: parts.first?.result.language,
      duration: offset, segments: segments.isEmpty || hasTextWithoutSegments ? nil : segments)
    let timing = TranscriptionResultWithTiming(
      result: result,
      uploadTime: parts.reduce(0) { $0 + $1.uploadTime },
      downloadTime: parts.reduce(0) { $0 + $1.downloadTime },
      totalNetworkTime: parts.reduce(0) { $0 + $1.totalNetworkTime })
    return (timing, modelsUsed.joined(separator: " + "))
  }

  /// Transcribes with the given model. If it runs on OpenRouter and fails or exceeds the
  /// fallback timeout, retries once with Whisper Turbo (on Groq when a Groq key is available,
  /// otherwise via OpenRouter pinned to Groq). Returns the result and the model that produced it,
  /// for history.
  func transcribe(
    audioFileURL: URL, model: String, recordingDuration: TimeInterval
  ) async throws -> (TranscriptionResultWithTiming, String) {
    let option = TranscriptionData.option(for: model)
    let provider = option?.provider ?? .groq

    guard provider == .openRouter else {
      let result = try await apiClient.transcribeAudio(
        fileURL: audioFileURL, apiKey: settingsManager.apiKey(for: provider), model: model,
        provider: provider, extraFields: option?.extraFields ?? [:])
      return (result, model)
    }

    let fallback = TranscriptionData.fallbackOption(
      for: model,
      hasGroqKey: settingsManager.hasAPIKey(for: .groq),
      hasOpenRouterKey: settingsManager.hasAPIKey(for: .openRouter)
    )
    let timeout = fallback != nil
      ? Self.fallbackTimeout(forRecordingDuration: recordingDuration)
      : nil

    do {
      let result = try await apiClient.transcribeAudio(
        fileURL: audioFileURL, apiKey: settingsManager.apiKey(for: .openRouter), model: model,
        provider: .openRouter, extraFields: option?.extraFields ?? [:],
        timeout: timeout)
      return (result, model)
    } catch {
      guard !Task.isCancelled, let fallback else { throw error }
      log(
        "\(model) failed or timed out (\(error.localizedDescription)); falling back to \(fallback.value) (\(fallback.provider.displayName))",
        category: loggerCategory, level: .warning)
      let result = try await apiClient.transcribeAudio(
        fileURL: audioFileURL, apiKey: settingsManager.apiKey(for: fallback.provider),
        model: fallback.value, provider: fallback.provider, extraFields: fallback.extraFields)
      return (result, fallback.value)
    }
  }
}

enum TranscriptionError: LocalizedError {
  case noAPIKey(APIProvider)
  case noMicrophonePermission
  case recordingFailed(Error)
  case recordingStopFailed
  case transcriptionFailed(Error)
  case autoPasteFailed(String)
  /// Writing for the user or starting an agent failed. Carries the message shown.
  case assistantFailed(String)

  var errorDescription: String? {
    switch self {
    case .noAPIKey(let provider):
      return provider.missingKeyMessage
    case .noMicrophonePermission:
      return "Please grant microphone permission to record audio"
    case .recordingFailed(let error):
      return "Failed to start recording: \(error.localizedDescription)"
    case .recordingStopFailed:
      return "Failed to stop recording"
    case .transcriptionFailed(let error):
      return "Transcription failed: \(error.localizedDescription)"
    case .autoPasteFailed(let message):
      return message
    case .assistantFailed(let message):
      return message
    }
  }
}
