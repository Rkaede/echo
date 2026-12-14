import Foundation
import XCTest

@testable import Echo

/// Synthetic 16 kHz mono 16-bit WAV files, laid out the way AVAudioRecorder writes them while
/// recording: a padding chunk before the data, and a data size that is a placeholder until
/// the file is closed. No real speech or personal audio.
enum SyntheticWAV {
  static func header(statedDataSize: UInt32, withFiller: Bool = true) -> Data {
    var data = Data()
    func append32(_ value: UInt32) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    func append16(_ value: UInt16) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    data.append(contentsOf: Array("RIFF".utf8))
    append32(0)
    data.append(contentsOf: Array("WAVE".utf8))
    data.append(contentsOf: Array("fmt ".utf8))
    append32(16)
    append16(1)  // PCM
    append16(1)  // mono
    append32(16_000)
    append32(32_000)
    append16(2)
    append16(16)
    if withFiller {
      data.append(contentsOf: Array("FLLR".utf8))
      append32(10)
      data.append(Data(count: 10))
    }
    data.append(contentsOf: Array("data".utf8))
    append32(statedDataSize)
    return data
  }

  /// A ramp of samples, so order and gaps show up in comparisons.
  static func samples(_ count: Int, startingAt start: Int = 0) -> Data {
    var data = Data()
    for index in start..<(start + count) {
      let value = Int16(truncatingIfNeeded: index * 7)
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    return data
  }

  /// A whole file. `statedDataSize` nil writes the true size, as a closed file has.
  static func data(samples count: Int, statedDataSize: UInt32?) -> Data {
    let body = samples(count)
    var file = header(statedDataSize: statedDataSize ?? UInt32(body.count))
    file.append(body)
    let riffSize = UInt32(file.count - 8).littleEndian
    withUnsafeBytes(of: riffSize) { file.replaceSubrange(4..<8, with: $0) }
    return file
  }
}

final class LiveTranscriptionConfigXCTests: XCTestCase {
  func testStorageRoundTripsAndEmptyMeansOff() {
    for model in LiveTranscriptionModel.allCases {
      for route in LiveTranscriptionRoute.allCases {
        let config = LiveTranscriptionConfig(model: model, route: route)
        XCTAssertEqual(LiveTranscriptionConfig(storageValue: config.storageValue), config)
      }
    }
    XCTAssertNil(LiveTranscriptionConfig(storageValue: ""))
    XCTAssertNil(LiveTranscriptionConfig(storageValue: "groq:scribe_v3_live"))
    XCTAssertNil(LiveTranscriptionConfig(storageValue: "elevenlabs:scribe_v3_live:other"))
    XCTAssertEqual(
      LiveTranscriptionConfig(storageValue: "elevenlabs:scribe_v3_live:edit")?.nativeEditing, true)
  }

  func testEditingIsOnlyOfferedDirectOnElevenLabs() {
    let relayed = LiveTranscriptionConfig(model: .scribeV3Live, route: .openRouter, nativeEditing: true)
    XCTAssertFalse(relayed.nativeEditing)
    XCTAssertNil(relayed.request(apiKey: "k").url?.query?.range(of: "transcript_edit"))
  }

  func testProfilesAreOffByDefault() {
    let profile = Profile(
      id: "p", title: "P", isDefault: false, isEnabled: true, shortcut: nil,
      transcriptionModel: "whisper-large-v3-turbo", postProcessingEnabled: false,
      postProcessingPrompt: "", postProcessingModel: "", iconName: nil, iconColor: nil,
      createdAt: Date(), updatedAt: Date())
    XCTAssertNil(profile.liveTranscriptionConfig)
  }

  func testOpenRouterRequestUsesBearerKeyAndTheEscapedModelSlug() throws {
    let request = LiveTranscriptionConfig(model: .scribeV3Live, route: .openRouter)
      .request(apiKey: "sk-or-test")
    let url = try XCTUnwrap(request.url?.absoluteString)
    XCTAssertTrue(url.hasPrefix("wss://openrouter.ai/api/alpha/realtime?model=elevenlabs%2Fscribe-v3-live"))
    XCTAssertTrue(url.contains("audio_format=pcm_16000"))
    XCTAssertTrue(url.contains("commit_strategy=manual"))
    XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-or-test")
    XCTAssertNil(request.value(forHTTPHeaderField: "xi-api-key"))
    XCTAssertFalse(url.contains("sk-or-test"))
  }

  func testDirectRequestUsesTheElevenLabsKeyHeaderAndModelID() throws {
    let request = LiveTranscriptionConfig(
      model: .scribeV2Realtime, route: .elevenLabs, nativeEditing: true
    ).request(apiKey: "xi-test")
    let components = try XCTUnwrap(URLComponents(url: request.url!, resolvingAgainstBaseURL: false))
    XCTAssertEqual(components.host, "api.elevenlabs.io")
    XCTAssertEqual(components.path, "/v1/speech-to-text/realtime")
    let query = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value) })
    XCTAssertEqual(query["model_id"], "scribe_v2_realtime")
    XCTAssertEqual(query["transcript_edit"], LiveTranscriptionConfig.editInstruction)
    XCTAssertEqual(request.value(forHTTPHeaderField: "xi-api-key"), "xi-test")
    XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
  }

  func testAudioChunkMessageMatchesTheProtocol() throws {
    let message = ScribeProtocol.audioChunk(Data([1, 2, 3, 4]), commit: true)
    let object = try XCTUnwrap(
      JSONSerialization.jsonObject(with: Data(message.utf8)) as? [String: Any])
    XCTAssertEqual(object["message_type"] as? String, "input_audio_chunk")
    XCTAssertEqual(object["audio_base_64"] as? String, Data([1, 2, 3, 4]).base64EncodedString())
    XCTAssertEqual(object["commit"] as? Bool, true)
    XCTAssertEqual(object["sample_rate"] as? Int, 16_000)
  }

  func testEventsParse() {
    XCTAssertEqual(ScribeEvent.parse(#"{"message_type":"session_started","session_id":"x"}"#), .sessionStarted)
    XCTAssertEqual(ScribeEvent.parse(#"{"message_type":"partial_transcript","text":"hel"}"#), .partial("hel"))
    XCTAssertEqual(ScribeEvent.parse(#"{"message_type":"committed_transcript","text":"Hello."}"#), .committed("Hello."))
    XCTAssertEqual(
      ScribeEvent.parse(#"{"message_type":"committed_transcript_with_timestamps","text":"Hi","words":[]}"#),
      .committed("Hi"))
    XCTAssertEqual(
      ScribeEvent.parse(#"{"message_type":"edited_transcript","text":"um hi","edited_text":"Hi."}"#),
      .edited(original: "um hi", edited: "Hi."))
    XCTAssertEqual(
      ScribeEvent.parse(#"{"message_type":"auth_error","error":"bad key"}"#),
      .error(type: "auth_error", message: "bad key"))
    XCTAssertEqual(
      ScribeEvent.parse(#"{"message_type":"quota_exceeded","error":"x"}"#),
      .error(type: "quota_exceeded", message: "x"))
    XCTAssertEqual(
      ScribeEvent.parse(#"{"error":{"code":402,"message":"Insufficient credits"}}"#),
      .error(type: "openrouter_402", message: "Insufficient credits"))
    XCTAssertEqual(ScribeEvent.parse(#"{"message_type":"speaker_names"}"#), .ignored("speaker_names"))
    if case .error = ScribeEvent.parse("not json") {} else { XCTFail("Unreadable messages are errors") }
  }

  func testTranscriptKeepsCommittedSegmentsInOrderAndNeverIncludesPartials() {
    var transcript = ScribeTranscript()
    transcript.apply(.partial("first"))
    transcript.apply(.committed("First part."))
    transcript.apply(.partial(""))  // keepalive
    transcript.apply(.partial("second pa"))
    XCTAssertEqual(transcript.text, "First part.")
    transcript.apply(.committed(" Second part. "))
    XCTAssertEqual(transcript.text, "First part. Second part.")
    XCTAssertTrue(transcript.sawPartial)
  }

  func testEditsArriveOutOfOrderAndFallBackToCommittedText() {
    var transcript = ScribeTranscript()
    transcript.apply(.committed("um so first"))
    transcript.apply(.committed("uh second"))
    transcript.apply(.edited(original: "uh second", edited: "Second."))
    XCTAssertFalse(transcript.isFullyEdited)
    XCTAssertEqual(transcript.editedText, "um so first Second.")
    transcript.apply(.edited(original: "um so first", edited: "So first."))
    XCTAssertTrue(transcript.isFullyEdited)
    XCTAssertEqual(transcript.editedText, "So first. Second.")
    XCTAssertEqual(transcript.text, "um so first uh second")
  }
}

final class RecordingFileTailerXCTests: XCTestCase {
  private var directory: URL!

  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory
      .appendingPathComponent("echo-tailer-tests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }

  override func tearDownWithError() throws {
    try? FileManager.default.removeItem(at: directory)
  }

  func testReadsSamplesAsTheFileGrowsAndOnlyWholeSamples() throws {
    let url = directory.appendingPathComponent("growing.wav")
    let header = SyntheticWAV.header(statedDataSize: 0)
    // Only part of the header so far.
    try header.prefix(20).write(to: url)
    let tailer = RecordingFileTailer(url: url)
    XCTAssertEqual(try tailer.readAvailable(), Data())

    let first = SyntheticWAV.samples(100)
    let second = SyntheticWAV.samples(50, startingAt: 100)
    var file = header + first + second.prefix(31)  // an odd trailing byte
    try file.write(to: url)
    let read1 = try tailer.readAvailable()
    XCTAssertEqual(read1, first + second.prefix(30))

    file = header + first + second
    try file.write(to: url)
    let read2 = try tailer.readAvailable()
    XCTAssertEqual(read1 + read2, first + second)
    XCTAssertEqual(try tailer.readAvailable(), Data())
  }

  func testTheFinalReadStopsAtTheStatedDataSize() throws {
    let url = directory.appendingPathComponent("closed.wav")
    let body = SyntheticWAV.samples(200)
    let tailer = RecordingFileTailer(url: url)
    try (SyntheticWAV.header(statedDataSize: 0) + body.prefix(100)).write(to: url)
    XCTAssertEqual(try tailer.readAvailable(), body.prefix(100))

    // Closed: the true size is written and a metadata chunk follows the samples.
    var closed = SyntheticWAV.header(statedDataSize: UInt32(body.count)) + body
    closed.append(contentsOf: Array("LIST".utf8))
    closed.append(contentsOf: [4, 0, 0, 0, 1, 2, 3, 4])
    try closed.write(to: url)
    XCTAssertEqual(try tailer.readRemaining(), body.dropFirst(100))
    XCTAssertEqual(tailer.bytesRead, UInt64(body.count))
  }

  func testRejectsFilesThatAreNotTheExpectedFormat() throws {
    let notWAV = directory.appendingPathComponent("not.wav")
    try Data(repeating: 1, count: 64).write(to: notWAV)
    XCTAssertThrowsError(try RecordingFileTailer(url: notWAV).readAvailable())

    var stereo = SyntheticWAV.header(statedDataSize: 0)
    stereo[22] = 2
    let stereoURL = directory.appendingPathComponent("stereo.wav")
    try (stereo + SyntheticWAV.samples(10)).write(to: stereoURL)
    XCTAssertThrowsError(try RecordingFileTailer(url: stereoURL).readAvailable()) { error in
      XCTAssertEqual(error as? RecordingFileTailer.TailError, .unsupportedFormat)
    }
  }
}

final class DictationLatencyXCTests: XCTestCase {
  func testLatenciesAreMeasuredFromTheShortcuts() {
    var latency = DictationLatency(startTrigger: 100)
    latency.micReady = 100.14
    latency.firstAudio = 100.2
    latency.stopTrigger = 110
    latency.pastePosted = 110.6
    XCTAssertEqual(latency.micReadyLatency!, 0.14, accuracy: 1e-9)
    XCTAssertEqual(latency.firstAudioLatency!, 0.2, accuracy: 1e-9)
    XCTAssertEqual(latency.stopToPasteLatency!, 0.6, accuracy: 1e-9)
  }

  func testMissingOrOutOfOrderMarksAreUnknownNotZero() {
    var latency = DictationLatency(startTrigger: 100)
    XCTAssertNil(latency.micReadyLatency)
    XCTAssertNil(latency.stopToPasteLatency)
    latency.stopTrigger = 110
    latency.pastePosted = 109
    XCTAssertNil(latency.stopToPasteLatency)
  }

  func testStagesAreStoredAsMillisecondsAndCarryNoText() throws {
    var latency = DictationLatency(startTrigger: 0)
    XCTAssertNil(latency.stagesJSON)
    latency.record(.recorderStop, 0.0012)
    latency.record(.cleanup, from: 1, to: 1.25)
    latency.record(.paste, -1)  // ignored
    latency.record(
      http: HTTPRequestTiming(
        domainLookup: nil, connect: nil, secureConnection: nil, requestTransfer: 0.05,
        waiting: 0.4, responseTransfer: 0.01, total: 0.5, reusedConnection: true))
    XCTAssertEqual(latency.connectionReused, true)
    let json = try XCTUnwrap(latency.stagesJSON)
    let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Double])
    XCTAssertEqual(object["recorder_stop"], 1)
    XCTAssertEqual(object["cleanup"], 250)
    XCTAssertEqual(object["http_wait"], 400)
    XCTAssertNil(object["paste"])
    XCTAssertNil(object["http_dns"])
    XCTAssertTrue(latency.logDescription.contains("reused=true"))
  }
}

final class TranscriptionChoiceXCTests: XCTestCase {
  private func profile(model: String = "whisper-large-v3-turbo", live: String = "") -> Profile {
    let created = Date(timeIntervalSince1970: 1_797_200_000)
    return Profile(
      id: "p1", title: "Coding", isDefault: false, isEnabled: true, shortcut: nil,
      transcriptionModel: model, postProcessingEnabled: false, postProcessingPrompt: "",
      postProcessingModel: "", iconName: nil, iconColor: nil, createdAt: created,
      updatedAt: created, liveTranscription: live)
  }

  func testChoiceReadsLiveBeforeTheUploadModel() {
    XCTAssertEqual(TranscriptionChoice(profile: profile()), .upload("whisper-large-v3-turbo"))
    XCTAssertEqual(
      TranscriptionChoice(profile: profile(live: "openrouter:scribe_v2_realtime")),
      .live(.scribeV2Realtime, .openRouter))
  }

  func testChoosingALiveModelKeepsTheUploadModelAsTheFallback() {
    var edited = profile(model: "microsoft/mai-transcribe-2.5")
    TranscriptionChoice.live(.scribeV3Live, .elevenLabs).apply(to: &edited)
    XCTAssertEqual(edited.transcriptionModel, "microsoft/mai-transcribe-2.5")
    XCTAssertEqual(edited.liveTranscription, "elevenlabs:scribe_v3_live")
  }

  func testChoosingAnUploadModelTurnsLiveOff() {
    var edited = profile(live: "elevenlabs:scribe_v3_live:edit")
    TranscriptionChoice.upload("whisper-large-v3").apply(to: &edited)
    XCTAssertEqual(edited.transcriptionModel, "whisper-large-v3")
    XCTAssertNil(edited.liveTranscriptionConfig)
  }

  func testTidyingSurvivesAModelChangeButNotAMoveToOpenRouter() {
    var edited = profile(live: "elevenlabs:scribe_v3_live:edit")
    TranscriptionChoice.live(.scribeV2Realtime, .elevenLabs).apply(to: &edited)
    XCTAssertEqual(edited.liveTranscription, "elevenlabs:scribe_v2_realtime:edit")
    TranscriptionChoice.live(.scribeV2Realtime, .openRouter).apply(to: &edited)
    XCTAssertEqual(edited.liveTranscription, "openrouter:scribe_v2_realtime")
  }

  func testEveryLiveModelIsOfferedOnBothRoutes() {
    XCTAssertEqual(
      TranscriptionChoice.liveChoices.count,
      LiveTranscriptionModel.allCases.count * LiveTranscriptionRoute.allCases.count)
    XCTAssertEqual(Set(TranscriptionChoice.liveChoices).count, TranscriptionChoice.liveChoices.count)
  }
}
