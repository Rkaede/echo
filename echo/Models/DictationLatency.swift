import Foundation

/// The clock every latency mark uses: seconds of system uptime. Monotonic, and the same clock
/// the event tap stamps shortcuts with, so a key press and a later stage compare directly.
enum MonotonicClock {
  static func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
}

/// How the words of a dictation were transcribed.
enum TranscriptionPath: String, Equatable, CaseIterable {
  /// The recording was uploaded after it stopped.
  case batch
  /// A live transcription streamed during the recording produced the text.
  case live
  /// A live transcription was tried but abandoned, and the recording was uploaded instead.
  case liveFallback = "live_fallback"
}

/// What one dictation's waits were, from the shortcut to the paste. Carries no transcript,
/// screen text, clipboard data, keys or audio, so it can be logged and stored freely.
///
/// Marks are monotonic times (`MonotonicClock`). Stages are elapsed seconds measured directly
/// around each step; some overlap (the screen is read while the transcript is on its way), so
/// they are not meant to be summed.
struct DictationLatency: Equatable {
  enum Stage: String, CaseIterable {
    case recorderStop = "recorder_stop"
    case routing
    case transcription
    case httpDomainLookup = "http_dns"
    case httpConnect = "http_connect"
    case httpSecureConnection = "http_tls"
    case httpRequestTransfer = "http_send"
    case httpWaiting = "http_wait"
    case httpResponseTransfer = "http_receive"
    case liveSocketReady = "live_socket_ready"
    case liveFirstPartial = "live_first_partial"
    case liveStopToFinal = "live_stop_to_final"
    case contextWait = "context_wait"
    case historyAudioCopy = "history_audio_copy"
    case cleanup
    case pasteRestoreWait = "paste_restore_wait"
    case pasteModifierWait = "paste_modifier_wait"
    case paste
  }

  let sessionID: UUID
  /// When the start shortcut was seen (or the start was requested, without a shortcut).
  var startTrigger: TimeInterval
  /// When capture started successfully, before the start sound.
  var micReady: TimeInterval?
  /// When the recorder first showed recorded audio, where that can be observed.
  var firstAudio: TimeInterval?
  /// When the stop shortcut was seen: Fn released, or the second press of a toggle.
  var stopTrigger: TimeInterval?
  /// When Cmd+V was posted. The target app does not acknowledge insertion.
  var pastePosted: TimeInterval?
  var inputWireless: Bool?
  /// Whether the transcription request went out on a reused connection; nil when unknown
  /// (live transcription, a split recording, or no metrics).
  var connectionReused: Bool?
  var path: TranscriptionPath = .batch
  private(set) var stages: [Stage: TimeInterval] = [:]

  init(sessionID: UUID = UUID(), startTrigger: TimeInterval) {
    self.sessionID = sessionID
    self.startTrigger = startTrigger
  }

  mutating func record(_ stage: Stage, _ seconds: TimeInterval?) {
    guard let seconds, seconds >= 0, seconds.isFinite else { return }
    stages[stage] = seconds
  }

  mutating func record(_ stage: Stage, from start: TimeInterval, to end: TimeInterval) {
    record(stage, end - start)
  }

  func duration(of stage: Stage) -> TimeInterval? { stages[stage] }

  /// Adds the phases of the transcription request.
  mutating func record(http timing: HTTPRequestTiming?) {
    guard let timing else { return }
    connectionReused = timing.reusedConnection
    record(.httpDomainLookup, timing.domainLookup)
    record(.httpConnect, timing.connect)
    record(.httpSecureConnection, timing.secureConnection)
    record(.httpRequestTransfer, timing.requestTransfer)
    record(.httpWaiting, timing.waiting)
    record(.httpResponseTransfer, timing.responseTransfer)
  }

  static func elapsed(from start: TimeInterval?, to end: TimeInterval?) -> TimeInterval? {
    guard let start, let end, end >= start else { return nil }
    return end - start
  }

  /// Start shortcut to capture started.
  var micReadyLatency: TimeInterval? { Self.elapsed(from: startTrigger, to: micReady) }
  /// Start shortcut to the first recorded audio.
  var firstAudioLatency: TimeInterval? { Self.elapsed(from: startTrigger, to: firstAudio) }
  /// Stop shortcut to Cmd+V posted.
  var stopToPasteLatency: TimeInterval? { Self.elapsed(from: stopTrigger, to: pastePosted) }

  /// Stage durations in milliseconds as JSON, keyed by `Stage` raw value, sorted for stable
  /// output. Nil when nothing was measured.
  var stagesJSON: String? {
    guard !stages.isEmpty else { return nil }
    let object = Dictionary(
      uniqueKeysWithValues: stages.map { ($0.key.rawValue, ($0.value * 1000).rounded()) })
    guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  /// One log line with every figure, in milliseconds. Safe to log: no text of any kind.
  var logDescription: String {
    func ms(_ value: TimeInterval?) -> String {
      value.map { String(format: "%.0f", $0 * 1000) } ?? "-"
    }
    let stageList = Stage.allCases.compactMap { stage in
      stages[stage].map { "\(stage.rawValue)=\(ms($0))" }
    }
    return "session=\(sessionID.uuidString.prefix(8)) path=\(path.rawValue) "
      + "wireless=\(inputWireless.map(String.init) ?? "-") "
      + "reused=\(connectionReused.map(String.init) ?? "-") "
      + "mic_ready=\(ms(micReadyLatency))ms first_audio=\(ms(firstAudioLatency))ms "
      + "stop_to_paste=\(ms(stopToPasteLatency))ms "
      + stageList.joined(separator: " ")
  }
}
