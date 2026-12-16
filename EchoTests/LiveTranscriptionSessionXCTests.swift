import Foundation
import XCTest

@testable import Echo

/// A scripted realtime server. Records what Echo sends and lets a test push server messages.
final class MockRealtimeTransport: RealtimeTransport, @unchecked Sendable {
  private let lock = NSLock()
  private var sent: [String] = []
  private var inbox: [String] = []
  private var receivers: [CheckedContinuation<String, Error>] = []
  private var closedFlag = false
  private var connected = false
  /// Called for each message Echo sends, e.g. to answer a commit.
  var onSend: ((String, MockRealtimeTransport) -> Void)?
  var failSends = false

  var sentMessages: [String] { lock.withLock { sent } }
  var isClosed: Bool { lock.withLock { closedFlag } }
  var didConnect: Bool { lock.withLock { connected } }

  /// The audio Echo sent, in order, and how many commits.
  var sentAudio: (audio: Data, commits: Int) {
    var audio = Data()
    var commits = 0
    for message in sentMessages {
      guard let object = try? JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any]
      else { continue }
      audio.append(Data(base64Encoded: object["audio_base_64"] as? String ?? "") ?? Data())
      if object["commit"] as? Bool == true { commits += 1 }
    }
    return (audio, commits)
  }

  func connect() { lock.withLock { connected = true } }

  func send(_ text: String) async throws {
    let shouldFail = lock.withLock { () -> Bool in
      if failSends || closedFlag { return true }
      sent.append(text)
      return false
    }
    if shouldFail { throw URLError(.networkConnectionLost) }
    onSend?(text, self)
  }

  func receive() async throws -> String {
    try await withCheckedThrowingContinuation { continuation in
      lock.lock()
      if closedFlag {
        lock.unlock()
        continuation.resume(throwing: URLError(.cancelled))
      } else if !inbox.isEmpty {
        let message = inbox.removeFirst()
        lock.unlock()
        continuation.resume(returning: message)
      } else {
        receivers.append(continuation)
        lock.unlock()
      }
    }
  }

  func push(_ message: String) {
    lock.lock()
    if let receiver = receivers.first {
      receivers.removeFirst()
      lock.unlock()
      receiver.resume(returning: message)
    } else {
      inbox.append(message)
      lock.unlock()
    }
  }

  /// The server drops the connection.
  func drop() {
    lock.lock()
    closedFlag = true
    let pending = receivers
    receivers = []
    lock.unlock()
    pending.forEach { $0.resume(throwing: URLError(.networkConnectionLost)) }
  }

  func close() { drop() }

  static let started = #"{"message_type":"session_started","session_id":"test"}"#
  static func committed(_ text: String) -> String {
    #"{"message_type":"committed_transcript","text":"\#(text)"}"#
  }
  static func isCommit(_ message: String) -> Bool { message.contains(#""commit":true"#) }
}

final class LiveTranscriptionSessionXCTests: XCTestCase {
  private var directory: URL!
  private var recording: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("echo-live-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    recording = directory.appendingPathComponent("recording.wav")
    try SyntheticWAV.header(statedDataSize: 0).write(to: recording)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  private func append(_ data: Data) throws {
    let handle = try FileHandle(forWritingTo: recording)
    try handle.seekToEnd()
    try handle.write(contentsOf: data)
    try handle.close()
  }

  private func makeSession(
    _ transport: MockRealtimeTransport, limits: LiveTranscriptionSession.Limits? = nil,
    editing: Bool = false, recordCost: (@Sendable (APICost) -> Void)? = nil
  ) -> LiveTranscriptionSession {
    var fast = LiveTranscriptionSession.Limits()
    fast.pumpInterval = 0.01
    fast.connectDeadline = 2
    fast.finalDeadline = 1
    fast.editGrace = 0.2
    return LiveTranscriptionSession(
      config: LiveTranscriptionConfig(model: .scribeV3Live, route: .elevenLabs, nativeEditing: editing),
      recordingURL: recording, recordingID: UUID(), transport: transport, limits: limits ?? fast,
      recordCost: recordCost)
  }

  private func waitUntil(
    timeout: TimeInterval = 2, _ condition: @escaping () async -> Bool
  ) async {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
      if await condition() { return }
      try? await Task.sleep(nanoseconds: 5_000_000)
    }
  }

  func testStreamsTheGrowingRecordingInOrderAndCommitsOnStop() async throws {
    let transport = MockRealtimeTransport()
    transport.onSend = { message, server in
      if MockRealtimeTransport.isCommit(message) { server.push(MockRealtimeTransport.committed("and the end.")) }
    }
    let session = makeSession(transport)
    await session.start()
    XCTAssertTrue(transport.didConnect)

    // Audio recorded before the session starts is held, then sent first.
    let early = SyntheticWAV.samples(1600)
    try append(early)
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertTrue(transport.sentMessages.isEmpty)
    transport.push(MockRealtimeTransport.started)
    let middle = SyntheticWAV.samples(16_000, startingAt: 1600)  // 1 s: sent in half-second chunks
    try append(middle)
    transport.push(#"{"message_type":"partial_transcript","text":"the beginn"}"#)
    transport.push(MockRealtimeTransport.committed("The beginning,"))
    await waitUntil { transport.sentAudio.audio.count == early.count + middle.count }

    // Stop: the recorder has closed the file with its last samples.
    let last = SyntheticWAV.samples(800, startingAt: 17_600)
    try append(last)
    let result = await session.finish()

    guard case .success(let outcome) = result else { return XCTFail("Expected text, got \(result)") }
    XCTAssertEqual(outcome.text, "The beginning, and the end.")
    XCTAssertNil(outcome.editedText)
    XCTAssertNotNil(outcome.socketReady)
    XCTAssertNotNil(outcome.firstPartial)
    let sent = transport.sentAudio
    XCTAssertEqual(sent.audio, early + middle + last)
    XCTAssertEqual(sent.commits, 1)
    XCTAssertTrue(MockRealtimeTransport.isCommit(transport.sentMessages.last!))
    XCTAssertTrue(transport.isClosed, "The socket is closed as soon as the text is in")
    for message in transport.sentMessages {
      let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])
      XCTAssertLessThanOrEqual(
        Data(base64Encoded: object["audio_base_64"] as! String)!.count,
        LiveTranscriptionSession.maxChunkBytes)
    }
  }

  func testNoSessionWithinTheConnectionDeadlineFails() async throws {
    let transport = MockRealtimeTransport()
    var limits = LiveTranscriptionSession.Limits()
    limits.connectDeadline = 0.05
    limits.pumpInterval = 0.01
    let session = makeSession(transport, limits: limits)
    await session.start()
    try append(SyntheticWAV.samples(320))
    await waitUntil { await session.isHealthy == false }
    let result = await session.finish()
    XCTAssertEqual(result, .failure(.connectTimeout))
    XCTAssertTrue(transport.sentMessages.isEmpty)
    XCTAssertTrue(transport.isClosed)
  }

  func testStopWhileStillConnectingWaitsOnlyUntilTheFinalDeadline() async throws {
    let transport = MockRealtimeTransport()
    var limits = LiveTranscriptionSession.Limits()
    limits.connectDeadline = 10
    limits.finalDeadline = 0.1
    let session = makeSession(transport, limits: limits)
    await session.start()
    let start = Date()
    let result = await session.finish()
    XCTAssertEqual(result, .failure(.finalTimeout))
    XCTAssertLessThan(Date().timeIntervalSince(start), 1)
  }

  func testAMissingFinalTextTimesOut() async throws {
    let transport = MockRealtimeTransport()  // never commits
    let session = makeSession(transport)
    await session.start()
    transport.push(MockRealtimeTransport.started)
    try append(SyntheticWAV.samples(1600))
    let result = await session.finish()
    XCTAssertEqual(result, .failure(.finalTimeout))
    XCTAssertTrue(transport.isClosed)
  }

  func testADroppedConnectionFails() async throws {
    let transport = MockRealtimeTransport()
    let session = makeSession(transport)
    await session.start()
    transport.push(MockRealtimeTransport.started)
    await waitUntil { await session.isHealthy == true }
    transport.drop()
    await waitUntil { await session.isHealthy == false }
    let result = await session.finish()
    XCTAssertEqual(result, .failure(.connectionLost))
  }

  func testAServerErrorFailsWithItsTypeOnly() async throws {
    let transport = MockRealtimeTransport()
    let session = makeSession(transport)
    await session.start()
    transport.push(#"{"message_type":"quota_exceeded","error":"details"}"#)
    await waitUntil { await session.isHealthy == false }
    let result = await session.finish()
    XCTAssertEqual(result, .failure(.server(type: "quota_exceeded")))
  }

  func testTooMuchAudioWaitingAbandonsTheStream() async throws {
    let transport = MockRealtimeTransport()
    var limits = LiveTranscriptionSession.Limits()
    limits.maxBufferedBytes = 1000
    limits.pumpInterval = 0.01
    let session = makeSession(transport, limits: limits)
    await session.start()
    try append(SyntheticWAV.samples(1000))
    await waitUntil { await session.isHealthy == false }
    let reason = await session.failureReason
    XCTAssertEqual(reason, .overflow)
  }

  func testCancellingNeverProducesTextAndIgnoresLateEvents() async throws {
    let transport = MockRealtimeTransport()
    let session = makeSession(transport)
    await session.start()
    transport.push(MockRealtimeTransport.started)
    await session.cancel()
    transport.push(MockRealtimeTransport.committed("late"))
    let result = await session.finish()
    XCTAssertEqual(result, .failure(.cancelled))
    XCTAssertTrue(transport.isClosed)
    XCTAssertFalse(transport.sentMessages.contains(where: MockRealtimeTransport.isCommit))
  }

  func testAudioSentBeforeCancellingIsCostedOnce() async throws {
    let costs = CostLog()
    let transport = MockRealtimeTransport()
    let session = makeSession(transport, editing: true) { costs.add($0) }
    await session.start()
    transport.push(MockRealtimeTransport.started)
    try append(SyntheticWAV.samples(16_000))
    await waitUntil { transport.sentAudio.audio.count == 32_000 }
    await session.cancel()
    await session.cancel()
    _ = await session.finish()

    XCTAssertEqual(costs.all.map(\.purpose), [.transcription, .cleanup])
    XCTAssertEqual(costs.all.first?.cost ?? 0, 0.22 / 3_600, accuracy: 1e-12)
  }

  func testAnAutomaticCommitJustBeforeStopStillWaitsForTheFinalSegment() async throws {
    let transport = MockRealtimeTransport()
    // The server's own commit of the first 30+ s arrives right after Echo's final commit,
    // followed by the segment for that commit.
    transport.onSend = { message, server in
      guard MockRealtimeTransport.isCommit(message) else { return }
      server.push(MockRealtimeTransport.committed("Thirty seconds of speech."))
      DispatchQueue.global().asyncAfter(deadline: .now() + 0.05) {
        server.push(MockRealtimeTransport.committed("Final words."))
      }
    }
    var limits = LiveTranscriptionSession.Limits()
    limits.pumpInterval = 0.01
    limits.autoCommitWindowBytes = 1000
    limits.lateCommitGrace = 0.5
    limits.maxBufferedBytes = 1_000_000
    let session = makeSession(transport, limits: limits)
    await session.start()
    transport.push(MockRealtimeTransport.started)
    try append(SyntheticWAV.samples(2000))
    let result = await session.finish()
    guard case .success(let outcome) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(outcome.text, "Thirty seconds of speech. Final words.")
  }

  func testEditedTextIsUsedWhenEveryEditArrivesAndCommittedTextFillsGaps() async throws {
    let transport = MockRealtimeTransport()
    transport.onSend = { message, server in
      guard MockRealtimeTransport.isCommit(message) else { return }
      server.push(MockRealtimeTransport.committed("uh second"))
      // Edits arrive out of order; the second segment's edit never comes.
      server.push(#"{"message_type":"edited_transcript","text":"um first","edited_text":"First."}"#)
    }
    let session = makeSession(transport, editing: true)
    await session.start()
    transport.push(MockRealtimeTransport.started)
    transport.push(MockRealtimeTransport.committed("um first"))
    let start = Date()
    let result = await session.finish()
    guard case .success(let outcome) = result else { return XCTFail("\(result)") }
    XCTAssertEqual(outcome.text, "um first uh second")
    XCTAssertEqual(outcome.editedText, "First. uh second")
    // Waited for the missing edit, but not indefinitely.
    XCTAssertLessThan(Date().timeIntervalSince(start), 0.9)
  }

  func testASendFailureFailsTheStream() async throws {
    let transport = MockRealtimeTransport()
    transport.failSends = true
    let session = makeSession(transport)
    await session.start()
    transport.push(MockRealtimeTransport.started)
    try append(SyntheticWAV.samples(320))
    let result = await session.finish()
    XCTAssertEqual(result, .failure(.connectionLost))
  }
}

/// Costs reported from the session's actor.
private final class CostLog: @unchecked Sendable {
  private let lock = NSLock()
  private var costs: [APICost] = []

  var all: [APICost] { lock.withLock { costs } }
  func add(_ cost: APICost) { lock.withLock { costs.append(cost) } }
}
