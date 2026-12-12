#!/usr/bin/env swift
// Latency probes for the dictation latency plan. Uses synthetic speech from `say`, never a
// personal recording, and prints timings only (no keys). Results stay on this Mac.
//
//   swift scripts/latency-probe.swift realtime <openrouter|elevenlabs> <scribe_v3_live|scribe_v2_realtime> [phrase]
//     Streams the phrase at real-time cadence, commits manually without trailing silence, and
//     reports socket readiness, first partial and stop-to-final. Shows whether the route accepts
//     manual commit and pcm_16000 (an error event or close says otherwise).
//
//   swift scripts/latency-probe.swift reuse <groq|openrouter> [idle seconds, e.g. 0 5 30 60 120]
//     Sends the same short transcription after each idle gap on one long-lived URLSession and
//     reports whether the connection was reused, with DNS/connect/TLS/send/wait/receive times.
//
// Keys come from OPENROUTER_API_KEY, ELEVENLABS_API_KEY or GROQ_API_KEY. Realtime sessions are
// billed by session time and batch requests by audio; each run is a few seconds of audio.

import Foundation

let arguments = CommandLine.arguments.dropFirst()
let environment = ProcessInfo.processInfo.environment

func fail(_ message: String) -> Never {
  FileHandle.standardError.write(Data((message + "\n").utf8))
  exit(1)
}

func synthesize(_ phrase: String) -> URL {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("echo-latency-probe-\(UUID().uuidString)")
  try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let url = directory.appendingPathComponent("speech.wav")
  let say = Process()
  say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
  say.arguments = ["-o", url.path, "--file-format=WAVE", "--data-format=LEI16@16000", phrase]
  try! say.run()
  say.waitUntilExit()
  guard say.terminationStatus == 0 else { fail("say failed") }
  return url
}

/// Sample data of a 16 kHz mono 16-bit WAV.
func pcm(of url: URL) -> Data {
  let data = try! Data(contentsOf: url)
  var position = 12
  while position + 8 <= data.count {
    let id = String(decoding: data[position..<position + 4], as: UTF8.self)
    let size = data[position + 4..<position + 8].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
    if id == "data" { return data[(position + 8)..<min(data.count, position + 8 + size)] }
    position += 8 + size + (size & 1)
  }
  fail("no data chunk")
}

func ms(_ seconds: TimeInterval?) -> String {
  seconds.map { String(format: "%.0f ms", $0 * 1000) } ?? "-"
}

func realtime(route: String, model: String, phrase: String) async {
  let samples = pcm(of: synthesize(phrase))
  var request: URLRequest
  switch route {
  case "openrouter":
    guard let key = environment["OPENROUTER_API_KEY"] else { fail("Set OPENROUTER_API_KEY") }
    let slug = "elevenlabs%2F" + model.replacingOccurrences(of: "_", with: "-")
    request = URLRequest(url: URL(string: "wss://openrouter.ai/api/alpha/realtime?model=\(slug)&audio_format=pcm_16000&commit_strategy=manual")!)
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
  case "elevenlabs":
    guard let key = environment["ELEVENLABS_API_KEY"] else { fail("Set ELEVENLABS_API_KEY") }
    request = URLRequest(url: URL(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime?model_id=\(model)&audio_format=pcm_16000&commit_strategy=manual")!)
    request.setValue(key, forHTTPHeaderField: "xi-api-key")
  default: fail("route must be openrouter or elevenlabs")
  }

  let start = Date()
  let task = URLSession.shared.webSocketTask(with: request)
  task.resume()
  var ready: TimeInterval?
  var firstPartial: TimeInterval?
  var stopAt: Date?
  var committed: [String] = []

  let receiver = Task {
    while true {
      guard let message = try? await task.receive(), case .string(let text) = message else {
        print("socket closed: \(task.closeCode.rawValue)")
        return
      }
      let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any] ?? [:]
      let type = object["message_type"] as? String ?? "?"
      switch type {
      case "session_started": ready = Date().timeIntervalSince(start); print("session_started after \(ms(ready))")
      case "partial_transcript":
        if firstPartial == nil, !(object["text"] as? String ?? "").isEmpty {
          firstPartial = Date().timeIntervalSince(start)
        }
      case "committed_transcript", "committed_transcript_with_timestamps":
        committed.append(object["text"] as? String ?? "")
        if let stopAt {
          print("final after stop: \(ms(Date().timeIntervalSince(stopAt)))")
          print("text: \(committed.joined(separator: " "))")
          task.cancel(with: .normalClosure, reason: nil)
          return
        }
      default:
        // Errors carry a type; print it and the server's message for the protocol check.
        print("event \(type): \(text.prefix(300))")
      }
    }
  }

  // Real-time cadence: 100 ms chunks every 100 ms, sent as soon as the socket is open.
  let chunk = 3200
  var offset = samples.startIndex
  while offset < samples.endIndex {
    let end = min(offset + chunk, samples.endIndex)
    let message: [String: Any] = [
      "message_type": "input_audio_chunk", "audio_base_64": samples[offset..<end].base64EncodedString(),
      "commit": false, "sample_rate": 16000,
    ]
    let json = String(decoding: try! JSONSerialization.data(withJSONObject: message), as: UTF8.self)
    do { try await task.send(.string(json)) } catch { print("send failed: \(error)"); break }
    offset = end
    try? await Task.sleep(nanoseconds: 100_000_000)
  }
  stopAt = Date()
  let commit = #"{"message_type":"input_audio_chunk","audio_base_64":"","commit":true,"sample_rate":16000}"#
  try? await task.send(.string(commit))
  let deadline = Task { try? await Task.sleep(nanoseconds: 5_000_000_000); task.cancel(with: .goingAway, reason: nil) }
  await receiver.value
  deadline.cancel()
  print("socket ready \(ms(ready)), first partial \(ms(firstPartial)) from start, \(committed.count) committed segment(s)")
}

final class MetricsDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  var metrics: URLSessionTaskMetrics?
  func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
    self.metrics = metrics
  }
}

func reuse(provider: String, gaps: [Double]) async {
  let audio = try! Data(contentsOf: synthesize("Testing connection reuse."))
  let (url, key, model): (String, String?, String) = provider == "groq"
    ? ("https://api.groq.com/openai/v1/audio/transcriptions", environment["GROQ_API_KEY"], "whisper-large-v3-turbo")
    : ("https://openrouter.ai/api/v1/audio/transcriptions", environment["OPENROUTER_API_KEY"], "openai/whisper-large-v3-turbo")
  guard let key else { fail("Set the \(provider == "groq" ? "GROQ" : "OPENROUTER")_API_KEY") }
  let configuration = URLSessionConfiguration.default
  configuration.urlCache = nil
  let session = URLSession(configuration: configuration)
  let boundary = "probe-\(UUID().uuidString)"
  var body = Data()
  func field(_ name: String, _ value: String) {
    body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
  }
  body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"a.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
  body.append(audio)
  body.append(Data("\r\n".utf8))
  field("model", model)
  body.append(Data("--\(boundary)--\r\n".utf8))

  for gap in [0] + gaps {
    if gap > 0 {
      print("idle \(Int(gap)) s…")
      try? await Task.sleep(nanoseconds: UInt64(gap * 1_000_000_000))
    }
    var request = URLRequest(url: URL(string: url)!)
    request.httpMethod = "POST"
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
    request.httpBody = body
    let delegate = MetricsDelegate()
    do {
      let (_, response) = try await session.data(for: request, delegate: delegate)
      let status = (response as? HTTPURLResponse)?.statusCode ?? 0
      guard let metrics = delegate.metrics, let t = metrics.transactionMetrics.last else {
        print("status \(status), no metrics"); continue
      }
      func span(_ a: Date?, _ b: Date?) -> TimeInterval? { a.flatMap { a in b.map { $0.timeIntervalSince(a) } } }
      print(
        "after \(Int(gap)) s idle: status \(status) reused=\(t.isReusedConnection) proto=\(t.networkProtocolName ?? "?") "
          + "dns \(ms(span(t.domainLookupStartDate, t.domainLookupEndDate))) connect \(ms(span(t.connectStartDate, t.connectEndDate))) "
          + "tls \(ms(span(t.secureConnectionStartDate, t.secureConnectionEndDate))) send \(ms(span(t.requestStartDate, t.requestEndDate))) "
          + "wait \(ms(span(t.requestEndDate, t.responseStartDate))) receive \(ms(span(t.responseStartDate, t.responseEndDate))) "
          + "total \(ms(metrics.taskInterval.duration))")
    } catch {
      print("request failed: \(error.localizedDescription)")
    }
  }
}

let semaphore = DispatchSemaphore(value: 0)
Task {
  switch arguments.first {
  case "realtime":
    let rest = Array(arguments.dropFirst())
    guard rest.count >= 2 else { fail("usage: realtime <openrouter|elevenlabs> <model> [phrase]") }
    await realtime(
      route: rest[0], model: rest[1],
      phrase: rest.count > 2 ? rest[2...].joined(separator: " ")
        : "Echo pastes this into Xcode. Check the Kubernetes config and the PostgreSQL index, then ship it.")
  case "reuse":
    let rest = Array(arguments.dropFirst())
    guard let provider = rest.first else { fail("usage: reuse <groq|openrouter> [gaps]") }
    let gaps = rest.dropFirst().compactMap(Double.init)
    await reuse(provider: provider, gaps: gaps.isEmpty ? [5, 30, 60, 120] : gaps)
  default:
    fail("usage: latency-probe.swift realtime|reuse …")
  }
  semaphore.signal()
}
semaphore.wait()
