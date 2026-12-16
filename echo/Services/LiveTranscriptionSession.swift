import Foundation

/// A WebSocket as the live session uses it, so tests can stand in a scripted server.
protocol RealtimeTransport: AnyObject, Sendable {
  func connect()
  func send(_ text: String) async throws
  /// The next text message. Throws once the socket closes or fails.
  func receive() async throws -> String
  func close()
}

/// `RealtimeTransport` over `URLSessionWebSocketTask`, on APIClient's session.
final class URLSessionRealtimeTransport: RealtimeTransport, @unchecked Sendable {
  private let task: URLSessionWebSocketTask

  init(request: URLRequest, session: URLSession = APIClient.shared.session) {
    task = session.webSocketTask(with: request)
  }

  func connect() { task.resume() }

  func send(_ text: String) async throws {
    try await task.send(.string(text))
  }

  func receive() async throws -> String {
    switch try await task.receive() {
    case .string(let text): return text
    case .data(let data): return String(decoding: data, as: UTF8.self)
    @unknown default: return ""
    }
  }

  func close() {
    task.cancel(with: .normalClosure, reason: nil)
  }
}

/// Streams one recording to a Scribe realtime model while it is being made, and turns the
/// committed segments into the transcript when it stops.
///
/// One socket per dictation, opened with capture and closed as soon as the final text is in,
/// the session fails, or it is cancelled. It is never kept between recordings: OpenRouter bills
/// by session time. Any failure leaves the local recording to be uploaded as usual, and a
/// cancelled session never produces text.
actor LiveTranscriptionSession {
  struct Limits: Equatable {
    /// From start to `session_started`. Until then audio is buffered.
    var connectDeadline: TimeInterval = 3
    /// From stop to the final committed text.
    var finalDeadline: TimeInterval = 1.5
    /// How long to wait for ElevenLabs' edits once the final text is in. On a miss, the
    /// committed text is used for the segments still unedited.
    var editGrace: TimeInterval = 0.5
    /// Audio held while connecting or while the network lags; more abandons the stream.
    var maxBufferedBytes = ScribeProtocol.bytesPerSecond * 10
    /// How often the growing recording is read and sent. ElevenLabs suggests 0.1–1 s chunks.
    var pumpInterval: TimeInterval = 0.1
    /// After the final commit, wait this long for one more committed segment when the server
    /// may have been about to commit on its own (it does after ~36 s of uncommitted audio).
    var autoCommitWindowBytes = ScribeProtocol.bytesPerSecond * 30
    var lateCommitGrace: TimeInterval = 0.25
  }

  enum Failure: Error, Equatable {
    case connectTimeout
    case overflow
    case server(type: String)
    case connectionLost
    case finalTimeout
    case unreadableRecording
    case cancelled
    /// Ended by Echo, e.g. the profile changed mid-recording.
    case abandoned(String)

    var logDescription: String {
      switch self {
      case .connectTimeout: return "no session within the connection deadline"
      case .overflow: return "too much audio waiting to be sent"
      case .server(let type): return "server error \(type)"
      case .connectionLost: return "connection lost"
      case .finalTimeout: return "no final text within the deadline"
      case .unreadableRecording: return "recording could not be read"
      case .cancelled: return "cancelled"
      case .abandoned(let reason): return reason
      }
    }
  }

  struct Outcome: Equatable {
    /// Committed text, in order.
    let text: String
    /// ElevenLabs' edited text, when editing was on and produced any edits.
    let editedText: String?
    let socketReady: TimeInterval?
    let firstPartial: TimeInterval?
    /// From `finish` being called to the final text.
    let stopToFinal: TimeInterval
  }

  nonisolated let config: LiveTranscriptionConfig
  nonisolated let recordingID: UUID
  private let transport: RealtimeTransport
  private let tailer: RecordingFileTailer
  private let limits: Limits
  private let clock: @Sendable () -> TimeInterval
  /// Told what the audio sent cost, once, when the session ends.
  private let recordCost: (@Sendable (APICost) -> Void)?

  private let startedAt: TimeInterval
  private var socketReadyAt: TimeInterval?
  private var firstPartialAt: TimeInterval?
  private var pending: [Data] = []
  private var pendingBytes = 0
  private var sentBytes = 0
  private var bytesSinceLastCommitEvent = 0
  private var transcript = ScribeTranscript()
  private var commitsSent = 0
  private var commitEventsAfterFinal = 0
  private var finalCommitSent = false
  private var failure: Failure?
  private var finished = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  private var receiveTask: Task<Void, Never>?
  private var pumpTask: Task<Void, Never>?
  private var connectTimer: Task<Void, Never>?
  private var isSending = false

  init(
    config: LiveTranscriptionConfig, recordingURL: URL, recordingID: UUID,
    transport: RealtimeTransport, limits: Limits = Limits(),
    clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    recordCost: (@Sendable (APICost) -> Void)? = nil
  ) {
    self.config = config
    self.recordingID = recordingID
    self.transport = transport
    self.tailer = RecordingFileTailer(url: recordingURL)
    self.limits = limits
    self.clock = clock
    self.recordCost = recordCost
    self.startedAt = clock()
  }

  /// Opens the socket and starts sending the recording as it grows.
  func start() {
    transport.connect()
    receiveTask = Task { [weak self] in await self?.receiveLoop() }
    pumpTask = Task { [weak self] in await self?.pumpLoop() }
    let deadline = limits.connectDeadline
    connectTimer = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(deadline * 1_000_000_000))
      await self?.connectDeadlinePassed()
    }
  }

  var isHealthy: Bool { failure == nil }
  var failureReason: Failure? { failure }

  /// Called once the recorder has closed the file. Sends the last samples, commits without
  /// waiting for silence, and returns the transcript, or the reason it could not.
  func finish() async -> Result<Outcome, Failure> {
    let stopAt = clock()
    pumpTask?.cancel()
    pumpTask = nil
    if let failure { return .failure(failure) }

    do {
      let rest = try tailer.readRemaining()
      // How much went out while the user spoke shows whether the recorder writes its file
      // as it goes; if most of it is sent only now, streaming gains nothing.
      let before = Double(sentBytes + pendingBytes) / Double(ScribeProtocol.bytesPerSecond)
      log(
        String(
          format: "Live transcription: %.1f s of audio read during the recording, %.2f s at stop",
          before, Double(rest.count) / Double(ScribeProtocol.bytesPerSecond)),
        category: "LiveTranscription", level: .info)
      enqueue(rest)
    } catch {
      fail(.unreadableRecording)
      return .failure(.unreadableRecording)
    }
    if let failure { return .failure(failure) }

    // Connection setup, flush, commit and final text share one deadline from stop.
    let deadline = Task { [weak self, limits] in
      try? await Task.sleep(nanoseconds: UInt64(limits.finalDeadline * 1_000_000_000))
      await self?.finalDeadlinePassed()
    }
    defer { deadline.cancel() }

    while socketReadyAt == nil && failure == nil {
      await waitForChange()
    }
    if let failure { return .failure(failure) }

    await flush()
    if let failure { return .failure(failure) }
    // Counted once everything is out: a chunk still being sent is in neither total.
    let mayHaveAutoCommit = bytesSinceLastCommitEvent >= limits.autoCommitWindowBytes
    do {
      finalCommitSent = true
      commitsSent += 1
      try await transport.send(ScribeProtocol.audioChunk(Data(), commit: true))
    } catch {
      fail(.connectionLost)
      return .failure(.connectionLost)
    }

    while commitEventsAfterFinal == 0 && failure == nil {
      await waitForChange()
    }
    if let failure { return .failure(failure) }

    if mayHaveAutoCommit {
      // The server may have committed on its own just before our commit; if so, the segment
      // for our commit is still to come.
      await waitBriefly(limits.lateCommitGrace) { self.commitEventsAfterFinal >= 2 }
    }
    if config.nativeEditing {
      await waitBriefly(limits.editGrace) { self.transcript.isFullyEdited }
    }

    let outcome = Outcome(
      text: transcript.text,
      editedText: config.nativeEditing && !transcript.edits.isEmpty ? transcript.editedText : nil,
      socketReady: socketReadyAt.map { $0 - startedAt },
      firstPartial: firstPartialAt.map { $0 - startedAt },
      stopToFinal: clock() - stopAt)
    finished = true
    close()
    return .success(outcome)
  }

  /// Stops the stream for good. No text will come from it.
  func cancel(_ reason: Failure = .cancelled) {
    fail(reason)
  }

  // MARK: - Internals

  private func close() {
    pumpTask?.cancel()
    receiveTask?.cancel()
    connectTimer?.cancel()
    transport.close()
    resumeWaiters()
    // Audio that was sent is charged for, whether or not its text was used. A session ends
    // once: `fail` and `finish` both stop at the first.
    if let recordCost {
      let seconds = Double(sentBytes) / Double(ScribeProtocol.bytesPerSecond)
      APICost.live(config, seconds: seconds).forEach(recordCost)
    }
  }

  private func fail(_ reason: Failure) {
    guard failure == nil, !finished else { return }
    failure = reason
    log(
      "Live transcription stopped: \(reason.logDescription)",
      category: "LiveTranscription", level: reason == .cancelled ? .info : .warning)
    close()
  }

  private func connectDeadlinePassed() {
    if socketReadyAt == nil { fail(.connectTimeout) }
  }

  private func finalDeadlinePassed() {
    if !finished { fail(.finalTimeout) }
  }

  private func waitForChange() async {
    await withCheckedContinuation { waiters.append($0) }
  }

  private func resumeWaiters() {
    let current = waiters
    waiters = []
    current.forEach { $0.resume() }
  }

  /// Waits until `condition` holds, the session fails, or `seconds` pass.
  private func waitBriefly(_ seconds: TimeInterval, until condition: () -> Bool) async {
    guard !condition() else { return }
    let end = clock() + seconds
    let timer = Task { [weak self] in
      try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
      await self?.resumeWaiters()
    }
    defer { timer.cancel() }
    while !condition() && failure == nil && clock() < end {
      await waitForChange()
    }
  }

  private func pumpLoop() async {
    let interval = UInt64(limits.pumpInterval * 1_000_000_000)
    while !Task.isCancelled && failure == nil {
      do {
        enqueue(try tailer.readAvailable())
      } catch {
        fail(.unreadableRecording)
        return
      }
      await flush()
      try? await Task.sleep(nanoseconds: interval)
    }
  }

  /// Largest audio message: half a second, inside ElevenLabs' suggested 0.1–1 s.
  static let maxChunkBytes = ScribeProtocol.bytesPerSecond / 2

  private func enqueue(_ data: Data) {
    guard !data.isEmpty, failure == nil else { return }
    var offset = data.startIndex
    while offset < data.endIndex {
      let end = min(offset + Self.maxChunkBytes, data.endIndex)
      pending.append(Data(data[offset..<end]))
      offset = end
    }
    pendingBytes += data.count
    if pendingBytes > limits.maxBufferedBytes { fail(.overflow) }
  }

  /// Sends what is queued, in order, once the session has started. One sender at a time; a
  /// caller arriving while another sends waits for it, so the queue is empty when it returns.
  private func flush() async {
    while isSending && failure == nil { await waitForChange() }
    guard socketReadyAt != nil, failure == nil else { return }
    isSending = true
    defer {
      isSending = false
      resumeWaiters()
    }
    while !pending.isEmpty, failure == nil {
      let chunk = pending.removeFirst()
      pendingBytes -= chunk.count
      do {
        try await transport.send(ScribeProtocol.audioChunk(chunk, commit: false))
        sentBytes += chunk.count
        bytesSinceLastCommitEvent += chunk.count
      } catch {
        fail(.connectionLost)
      }
    }
  }

  private func receiveLoop() async {
    while !Task.isCancelled {
      let message: String
      do {
        message = try await transport.receive()
      } catch {
        if !finished { fail(.connectionLost) }
        return
      }
      handle(ScribeEvent.parse(message))
    }
  }

  private func handle(_ event: ScribeEvent) {
    guard failure == nil, !finished else { return }
    switch event {
    case .sessionStarted:
      if socketReadyAt == nil {
        socketReadyAt = clock()
        connectTimer?.cancel()
        Task { await self.flush() }
      }
    case .partial(let text):
      if firstPartialAt == nil, !text.isEmpty { firstPartialAt = clock() }
      transcript.apply(event)
    case .committed:
      transcript.apply(event)
      bytesSinceLastCommitEvent = 0
      if finalCommitSent { commitEventsAfterFinal += 1 }
    case .edited:
      transcript.apply(event)
    case .warning(let warning):
      log("Live transcription warning: \(warning.prefix(120))", category: "LiveTranscription", level: .info)
    case .error(let type, _):
      // The message may echo request details; only the type is logged.
      fail(.server(type: type))
    case .ignored:
      break
    }
    resumeWaiters()
  }
}
