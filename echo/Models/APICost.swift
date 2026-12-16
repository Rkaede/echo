import Foundation

/// What a request was made for. Stored with its cost, so the raw values must not change.
enum CostPurpose: String, CaseIterable {
  case transcription
  case cleanup
  /// Text written by a "Write for me" profile.
  case compose
  case draft
  case agent
  /// Choosing the profile from the screen.
  case routing
  /// Tidying and titling a note.
  case notes
  /// Rewriting a clean-up prompt from corrections.
  case tuning
  /// Describing how the user writes.
  case style

  var label: String {
    switch self {
    case .transcription: return "Transcription"
    case .cleanup: return "Clean-up"
    case .compose: return "Write for me"
    case .draft: return "Drafts"
    case .agent: return "Agents"
    case .routing: return "Picking a profile"
    case .notes: return "Notes"
    case .tuning: return "Prompt tuning"
    case .style: return "Writing style"
    }
  }

  var group: CostGroup {
    switch self {
    case .transcription: return .transcription
    case .cleanup: return .cleanup
    case .compose, .draft: return .writing
    case .agent: return .agents
    case .routing, .notes, .tuning, .style: return .other
    }
  }

  /// Whether the cost belongs to the History row being made. The rest can start
  /// during a dictation without being part of it.
  var belongsToHistoryRow: Bool {
    switch self {
    case .transcription, .cleanup, .compose, .draft, .agent: return true
    case .routing, .notes, .tuning, .style: return false
    }
  }
}

/// The few kinds of spending the costs chart tells apart.
enum CostGroup: Int, CaseIterable, Identifiable {
  case transcription, cleanup, writing, agents, other

  var id: Int { rawValue }

  var label: String {
    switch self {
    case .transcription: return "Transcription"
    case .cleanup: return "Clean-up"
    case .writing: return "Writing and drafts"
    case .agents: return "Agents"
    case .other: return "Other"
    }
  }
}

/// How a cost is known.
enum CostSource: String {
  /// The provider said what it charged.
  case reported
  /// Worked out from the usage in the reply and the provider's list price.
  case calculated
  /// Worked out afterwards from a History row made before Echo recorded costs.
  case estimated
}

/// What one request cost, in US dollars. It carries no text.
struct APICost: Equatable {
  var timestamp = Date()
  /// The History row the request was made for, if it has one.
  var historyID: UUID?
  let purpose: CostPurpose
  /// `APIProvider.rawValue`, or `APICost.elevenLabs`.
  let provider: String
  /// The model name sent to the provider.
  let model: String
  let cost: Double
  let source: CostSource

  /// ElevenLabs has no `APIProvider`: Echo only streams to it.
  static let elevenLabs = LiveTranscriptionRoute.elevenLabs.rawValue

  /// The History row that requests made by the current task belong to.
  @TaskLocal static var currentHistoryID: UUID?
}

// MARK: - Reading a reply

extension APICost {
  /// The cost of a successful transcription. OpenRouter says what it charged; for Groq it
  /// comes from the recording's length. Nil when neither is known.
  static func transcription(
    reply: Data, provider: APIProvider, model: String, audioSeconds: TimeInterval
  ) -> APICost? {
    let root = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any] ?? [:]
    let usage = root["usage"] as? [String: Any] ?? [:]
    return make(
      purpose: .transcription, provider: provider.rawValue, model: model,
      reported: number(usage["cost"]),
      calculated: SpeechPrice.of(model: model)?.cost(
        seconds: number(root["duration"]) ?? audioSeconds))
  }

  /// The cost of a successful chat reply, including one that was cut off or declined.
  static func chat(
    reply: Data, purpose: CostPurpose, provider: APIProvider, model: String
  ) -> APICost? {
    guard let root = (try? JSONSerialization.jsonObject(with: reply)) as? [String: Any],
      let usage = root["usage"] as? [String: Any]
    else { return nil }
    let tokens = provider == .anthropic ? TokenUsage(anthropic: usage) : TokenUsage(openAI: usage)
    return make(
      purpose: purpose, provider: provider.rawValue, model: model, reported: number(usage["cost"]),
      calculated: TokenPrice.of(model: model)?.cost(tokens))
  }

  /// The cost of `seconds` of audio streamed to a live model, and of having it tidied.
  static func live(_ config: LiveTranscriptionConfig, seconds: TimeInterval) -> [APICost] {
    guard seconds > 0 else { return [] }
    let provider = config.route.costProvider
    var costs = [
      make(
        purpose: .transcription, provider: provider, model: config.historyModelID, reported: nil,
        calculated: SpeechPrice.live.cost(seconds: seconds))
    ]
    if config.nativeEditing {
      costs.append(
        make(
          purpose: .cleanup, provider: provider, model: LiveTranscriptionConfig.nativeEditingModelID,
          reported: nil, calculated: SpeechPrice.liveEditing.cost(seconds: seconds)))
    }
    return costs.compactMap { $0 }
  }

  private static func make(
    purpose: CostPurpose, provider: String, model: String, reported: Double?, calculated: Double?
  ) -> APICost? {
    guard let cost = reported ?? calculated else { return nil }
    return APICost(
      historyID: purpose.belongsToHistoryRow ? currentHistoryID : nil, purpose: purpose,
      provider: provider, model: model, cost: cost,
      source: reported == nil ? .calculated : .reported)
  }

  private static func number(_ value: Any?) -> Double? { (value as? NSNumber)?.doubleValue }
}

extension LiveTranscriptionRoute {
  var costProvider: String {
    switch self {
    case .openRouter: return APIProvider.openRouter.rawValue
    case .elevenLabs: return APICost.elevenLabs
    }
  }
}

// MARK: - Prices

/// What transcribing an hour of audio costs, from the providers' price pages (December 2026).
struct SpeechPrice: Equatable {
  let perHour: Double
  /// A shorter recording is charged as this long.
  var minimumSeconds: Double = 0
  var roundsUpToSecond = false

  func cost(seconds: TimeInterval) -> Double {
    let length = roundsUpToSecond ? seconds.rounded(.up) : seconds
    return max(length, minimumSeconds) / 3_600 * perHour
  }

  /// Scribe v3 Live and v2 Realtime cost the same.
  static let live = SpeechPrice(perHour: 0.22)
  /// What ElevenLabs adds for tidying a live transcript.
  static let liveEditing = SpeechPrice(perHour: 0.066)

  /// A model uploads are sent to, by the name in `TranscriptionData`.
  static func of(model: String) -> SpeechPrice? {
    guard let option = TranscriptionData.option(for: model) else { return nil }
    // Whisper runs on Groq by either route, and Groq charges for at least ten seconds.
    let isWhisper = model.contains("whisper")
    return SpeechPrice(
      perHour: option.costPerHour, minimumSeconds: isWhisper ? 10 : 0,
      roundsUpToSecond: !isWhisper)
  }
}

/// The tokens one chat reply was billed for.
struct TokenUsage: Equatable {
  /// Input read in full, cached input left out.
  var input = 0
  var cachedInput = 0
  var cacheWrite = 0
  /// Reasoning included.
  var output = 0
  var webSearches = 0
}

extension TokenUsage {
  /// Groq and OpenRouter count cached tokens inside `prompt_tokens`.
  init(openAI usage: [String: Any]) {
    let details = usage["prompt_tokens_details"] as? [String: Any]
    cachedInput = details?["cached_tokens"] as? Int ?? 0
    input = max(0, (usage["prompt_tokens"] as? Int ?? 0) - cachedInput)
    output = usage["completion_tokens"] as? Int ?? 0
  }

  /// Anthropic counts them beside `input_tokens`.
  init(anthropic usage: [String: Any]) {
    input = usage["input_tokens"] as? Int ?? 0
    cachedInput = usage["cache_read_input_tokens"] as? Int ?? 0
    cacheWrite = usage["cache_creation_input_tokens"] as? Int ?? 0
    output = usage["output_tokens"] as? Int ?? 0
    webSearches =
      (usage["server_tool_use"] as? [String: Any])?["web_search_requests"] as? Int ?? 0
  }
}

/// What a chat model charges per million tokens, from the providers' price pages (December
/// 2026). Used when the reply does not say what it cost, which is always on Groq and Anthropic.
struct TokenPrice: Equatable {
  let input: Double
  let cachedInput: Double
  var cacheWrite: Double = 0
  let output: Double

  static let webSearch = 10.0 / 1_000
  /// Claude Haiku 5.5 charges more for the whole request once its prompt is over 100K tokens.
  static let haikuLongPromptTokens = 100_000

  private static let haiku = TokenPrice(input: 0.10, cachedInput: 0.01, cacheWrite: 0.125, output: 0.50)
  private static let haikuLongPrompt = TokenPrice(
    input: 0.50, cachedInput: 0.05, cacheWrite: 0.625, output: 2.50)

  /// A price by the model name sent to the provider. Claude and GPT OSS cost the same on
  /// OpenRouter as they do directly.
  static func of(model: String) -> TokenPrice? {
    switch model.replacingOccurrences(of: "anthropic/", with: "").replacingOccurrences(of: ".", with: "-") {
    case "claude-haiku-5-5": return haiku
    case "claude-sonnet-5-5":
      return TokenPrice(input: 2, cachedInput: 0.10, cacheWrite: 2.50, output: 10)
    case "claude-opus-5-5":
      return TokenPrice(input: 4, cachedInput: 0.20, cacheWrite: 5, output: 20)
    case "openai/gpt-oss-20b": return TokenPrice(input: 0.17, cachedInput: 0.085, output: 0.36)
    case "openai/gpt-oss-120b": return TokenPrice(input: 0.33, cachedInput: 0.165, output: 0.71)
    case "google/gemini-3-5-flash-lite":
      return TokenPrice(input: 0.30, cachedInput: 0.30, output: 2.50)
    default: return nil
    }
  }

  func cost(_ usage: TokenUsage) -> Double {
    let prompt = usage.input + usage.cachedInput + usage.cacheWrite
    let price = self == Self.haiku && prompt > Self.haikuLongPromptTokens ? Self.haikuLongPrompt : self
    let tokens =
      Double(usage.input) * price.input + Double(usage.cachedInput) * price.cachedInput
      + Double(usage.cacheWrite) * price.cacheWrite + Double(usage.output) * price.output
    return tokens / 1_000_000 + Double(usage.webSearches) * Self.webSearch
  }
}

// MARK: - Dictations from before costs were recorded

/// Works out roughly what a History row made before schema v13 cost, at today's prices.
struct CostEstimate {
  let historyID: UUID
  let timestamp: Date
  let kind: HistoryKind
  let duration: TimeInterval
  let transcriptionModel: String
  let transcriptCharacters: Int
  let cleanupModel: String?
  /// Nil when there is no cleaned text: none was asked for, or it failed.
  let cleanedCharacters: Int?

  /// Tokens the default clean-up prompt adds around a transcript, and what GPT OSS spends
  /// thinking before it answers, both measured in Echo's clean-up benchmark.
  static let promptTokens = 450
  static let reasoningTokens = 30
  static let charactersPerToken = 4

  /// What transcribing and cleaning up the row cost. Writing and agents are left out: the
  /// screen text and searches behind them were not kept, so any figure would be invented.
  var costs: [APICost] {
    [transcription, kind == .dictation ? cleanup : nil].compactMap { $0 }
  }

  private var transcription: APICost? {
    // A long recording names every model its parts used; the first did most of it.
    let model = transcriptionModel.components(separatedBy: " + ")[0]
    if let option = TranscriptionData.option(for: model) {
      return cost(
        .transcription, option.provider.rawValue, model,
        SpeechPrice.of(model: model)?.cost(seconds: duration))
    }
    let route = LiveTranscriptionRoute.allCases.first { route in
      LiveTranscriptionModel.allCases.contains {
        LiveTranscriptionConfig(model: $0, route: route).historyModelID == model
      }
    }
    return route.flatMap {
      cost(.transcription, $0.costProvider, model, SpeechPrice.live.cost(seconds: duration))
    }
  }

  private var cleanup: APICost? {
    guard let cleanupModel, let cleanedCharacters else { return nil }
    if cleanupModel == LiveTranscriptionConfig.nativeEditingModelID {
      return cost(
        .cleanup, APICost.elevenLabs, cleanupModel, SpeechPrice.liveEditing.cost(seconds: duration))
    }
    guard let option = PostProcessingModelOption.allOptions.first(where: { $0.value == cleanupModel })
    else { return nil }
    let reasoning = option.apiModel.contains("gpt-oss") ? Self.reasoningTokens : 0
    let usage = TokenUsage(
      input: Self.promptTokens + transcriptCharacters / Self.charactersPerToken,
      output: reasoning + cleanedCharacters / Self.charactersPerToken)
    return cost(
      .cleanup, option.provider.rawValue, option.apiModel,
      TokenPrice.of(model: option.apiModel)?.cost(usage))
  }

  private func cost(
    _ purpose: CostPurpose, _ provider: String, _ model: String, _ amount: Double?
  ) -> APICost? {
    amount.map {
      // A written or agent row would show only part of its cost, so it is not linked.
      APICost(
        timestamp: timestamp, historyID: kind == .dictation ? historyID : nil, purpose: purpose,
        provider: provider, model: model, cost: $0, source: .estimated)
    }
  }
}
