import Foundation

/// A speech-to-text model that transcribes while the user is still speaking.
enum LiveTranscriptionModel: String, CaseIterable, Identifiable {
  case scribeV3Live = "scribe_v3_live"
  case scribeV2Realtime = "scribe_v2_realtime"

  var id: String { rawValue }

  var label: String {
    switch self {
    case .scribeV3Live: return "Scribe v3 Live"
    case .scribeV2Realtime: return "Scribe v2 Realtime"
    }
  }

  /// ElevenLabs' `model_id`.
  var elevenLabsModelID: String { rawValue }

  /// OpenRouter's model slug for its realtime API.
  var openRouterModelID: String {
    switch self {
    case .scribeV3Live: return "elevenlabs/scribe-v3-live"
    case .scribeV2Realtime: return "elevenlabs/scribe-v2-realtime"
    }
  }
}

/// Who a live transcription is sent to. Each route uses its own key; Echo never switches a
/// profile from one to the other.
enum LiveTranscriptionRoute: String, CaseIterable, Identifiable {
  /// OpenRouter's realtime API, in public alpha. It relays ElevenLabs' own protocol.
  case openRouter = "openrouter"
  /// ElevenLabs directly, with an ElevenLabs key.
  case elevenLabs = "elevenlabs"

  var id: String { rawValue }

  var label: String {
    switch self {
    case .openRouter: return "OpenRouter (alpha)"
    case .elevenLabs: return "ElevenLabs"
    }
  }
}

/// A profile's live transcription choice. Stored in `profiles.live_transcription` as
/// `route:model` with an optional `:edit` suffix; an empty string means off (the default).
struct LiveTranscriptionConfig: Equatable, Hashable {
  var model: LiveTranscriptionModel
  var route: LiveTranscriptionRoute
  /// ElevenLabs' experimental transcript editing (direct route only: OpenRouter's support for
  /// it is unverified). Its text replaces clean-up for the live result.
  var nativeEditing: Bool = false

  /// What ElevenLabs is asked to do with each committed segment when editing is on.
  static let editInstruction =
    "Remove filler words (um, uh, you know) and false starts. Fix punctuation and capitalisation. Do not change, add or remove any other words."

  /// The model name kept in history for this configuration.
  var historyModelID: String {
    switch route {
    case .openRouter: return model.openRouterModelID
    case .elevenLabs: return "elevenlabs/\(model.elevenLabsModelID)"
    }
  }

  /// History's clean-up model name for text edited by ElevenLabs.
  static let nativeEditingModelID = "elevenlabs/transcript-edit"

  var storageValue: String {
    "\(route.rawValue):\(model.rawValue)" + (nativeEditing ? ":edit" : "")
  }

  init(model: LiveTranscriptionModel, route: LiveTranscriptionRoute, nativeEditing: Bool = false) {
    self.model = model
    self.route = route
    // Editing is only offered where it is documented.
    self.nativeEditing = nativeEditing && route == .elevenLabs
  }

  /// Nil for an empty or unrecognised value, which means live transcription is off.
  init?(storageValue: String) {
    let parts = storageValue.split(separator: ":").map(String.init)
    guard parts.count == 2 || parts.count == 3,
      let route = LiveTranscriptionRoute(rawValue: parts[0]),
      let model = LiveTranscriptionModel(rawValue: parts[1])
    else { return nil }
    if parts.count == 3 && parts[2] != "edit" { return nil }
    self.init(model: model, route: route, nativeEditing: parts.count == 3)
  }

  /// The WebSocket request: endpoint, query and key. Manual commits, so Echo decides when the
  /// last words are final instead of waiting for silence.
  func request(apiKey: String) -> URLRequest {
    var components: URLComponents
    var query: [URLQueryItem] = [
      URLQueryItem(name: "audio_format", value: "pcm_16000"),
      URLQueryItem(name: "commit_strategy", value: "manual"),
    ]
    switch route {
    case .openRouter:
      components = URLComponents(string: "wss://openrouter.ai/api/alpha/realtime")!
      query.insert(URLQueryItem(name: "model", value: model.openRouterModelID), at: 0)
    case .elevenLabs:
      components = URLComponents(string: "wss://api.elevenlabs.io/v1/speech-to-text/realtime")!
      query.insert(URLQueryItem(name: "model_id", value: model.elevenLabsModelID), at: 0)
      if nativeEditing {
        query.append(URLQueryItem(name: "transcript_edit", value: Self.editInstruction))
      }
    }
    components.queryItems = query
    // "/" in the OpenRouter slug is legal in a query, but the plan and docs show it escaped.
    components.percentEncodedQuery = components.percentEncodedQuery?
      .replacingOccurrences(of: "/", with: "%2F")
    var request = URLRequest(url: components.url!)
    switch route {
    case .openRouter:
      request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
      for (header, value) in APIProvider.openRouter.additionalHeaders {
        request.setValue(value, forHTTPHeaderField: header)
      }
    case .elevenLabs:
      request.setValue(apiKey, forHTTPHeaderField: "xi-api-key")
    }
    return request
  }
}

/// One entry in a profile's transcription model list: a model that transcribes while the user
/// speaks, or one the recording is uploaded to after they stop. A profile on a live model keeps
/// its upload model too, for when the live text does not arrive.
enum TranscriptionChoice: Hashable {
  case live(LiveTranscriptionModel, LiveTranscriptionRoute)
  case upload(String)

  /// Every live model on every route, ElevenLabs first for each model.
  static let liveChoices: [TranscriptionChoice] = LiveTranscriptionModel.allCases.flatMap { model in
    [LiveTranscriptionRoute.elevenLabs, .openRouter].map { .live(model, $0) }
  }

  init(profile: Profile) {
    if let config = profile.liveTranscriptionConfig {
      self = .live(config.model, config.route)
    } else {
      self = .upload(profile.transcriptionModel)
    }
  }

  /// Choosing a live model leaves the upload model alone; choosing an upload model turns live
  /// transcription off.
  func apply(to profile: inout Profile) {
    switch self {
    case .live(let model, let route):
      profile.liveTranscription = LiveTranscriptionConfig(
        model: model, route: route,
        nativeEditing: profile.liveTranscriptionConfig?.nativeEditing ?? false
      ).storageValue
    case .upload(let model):
      profile.transcriptionModel = model
      profile.liveTranscription = ""
    }
  }
}

// MARK: - Scribe realtime protocol

/// ElevenLabs Scribe's realtime messages, shared by both routes (OpenRouter relays the same
/// protocol). See https://elevenlabs.io/docs/api-reference/speech-to-text/v-1-speech-to-text-realtime
enum ScribeProtocol {
  static let sampleRate = 16_000
  static let bytesPerSecond = sampleRate * 2

  /// An `input_audio_chunk` message. A commit may carry no audio.
  static func audioChunk(_ pcm: Data, commit: Bool) -> String {
    let object: [String: Any] = [
      "message_type": "input_audio_chunk",
      "audio_base_64": pcm.base64EncodedString(),
      "commit": commit,
      "sample_rate": sampleRate,
    ]
    let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    return String(data: data, encoding: .utf8) ?? ""
  }
}

/// A message from the server.
enum ScribeEvent: Equatable {
  case sessionStarted
  /// Provisional text for the current segment. Never acted on.
  case partial(String)
  /// A finished segment.
  case committed(String)
  /// ElevenLabs' edit of a committed segment, matched to it by the original text.
  case edited(original: String, edited: String)
  case warning(String)
  /// Any error message type, such as `auth_error` or `quota_exceeded`.
  case error(type: String, message: String)
  /// A message Echo does not use.
  case ignored(String)

  static let errorTypes: Set<String> = [
    "error", "auth_error", "quota_exceeded", "commit_throttled", "unaccepted_terms",
    "rate_limited", "queue_overflow", "resource_exhausted", "session_time_limit_exceeded",
    "input_error", "chunk_size_exceeded", "insufficient_audio_activity", "transcriber_error",
    "invalid_request",
  ]

  static func parse(_ text: String) -> ScribeEvent {
    guard let data = text.data(using: .utf8),
      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    else { return .error(type: "invalid_message", message: "Unreadable message") }
    // OpenRouter reports its own failures as {"error": {"code", "message"}}.
    if let error = object["error"] as? [String: Any] {
      let code = error["code"].map { "\($0)" } ?? "error"
      return .error(type: "openrouter_\(code)", message: error["message"] as? String ?? "")
    }
    let type = object["message_type"] as? String ?? object["type"] as? String ?? ""
    let body = object["text"] as? String ?? ""
    switch type {
    case "session_started": return .sessionStarted
    case "partial_transcript": return .partial(body)
    case "committed_transcript", "committed_transcript_with_timestamps": return .committed(body)
    case "edited_transcript":
      return .edited(original: body, edited: object["edited_text"] as? String ?? body)
    case "warning": return .warning(object["warning"] as? String ?? "")
    default:
      if errorTypes.contains(type) || type.hasSuffix("_error") {
        return .error(type: type, message: object["error"] as? String ?? "")
      }
      return .ignored(type)
    }
  }
}

/// The text of a live transcription as it arrives: committed segments in order, the current
/// provisional partial, and any edits.
struct ScribeTranscript: Equatable {
  private(set) var committed: [String] = []
  private(set) var partial = ""
  /// Edits keyed by the committed text they replace. They can arrive late and out of order.
  private(set) var edits: [String: String] = [:]
  private(set) var sawPartial = false

  /// Applies an event. Returns true when it was a committed segment.
  @discardableResult
  mutating func apply(_ event: ScribeEvent) -> Bool {
    switch event {
    case .partial(let text):
      // Keepalive partials can be empty or repeat the last one.
      if !text.isEmpty {
        partial = text
        sawPartial = true
      }
      return false
    case .committed(let text):
      committed.append(text)
      partial = ""
      return true
    case .edited(let original, let edited):
      edits[original] = edited
      return false
    default:
      return false
    }
  }

  /// The committed text, segments joined in order. Partials are never included.
  var text: String {
    Self.join(committed)
  }

  /// Whether every non-empty committed segment has an edit.
  var isFullyEdited: Bool {
    committed.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty || edits[$0] != nil }
  }

  /// The edited text, using the committed text for any segment whose edit has not arrived.
  var editedText: String {
    Self.join(committed.map { edits[$0] ?? $0 })
  }

  static func join(_ segments: [String]) -> String {
    segments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }
}
