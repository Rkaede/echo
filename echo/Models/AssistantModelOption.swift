import Foundation

/// A model for the work clean-up models are too small for: writing on the user's behalf,
/// running agent tasks, and rewriting clean-up prompts. Clean-up itself stays on the fast
/// models in `PostProcessingModelOption`.
struct AssistantModelOption: Identifiable, Equatable {
  var id: String { value }
  /// Stored identifier for settings and history.
  let value: String
  /// Model identifier sent to the provider's chat completions API.
  let apiModel: String
  let label: String
  let provider: APIProvider
  let description: String
  /// Provider-specific JSON fields merged into each request body.
  let requestOptions: [String: Any]

  static func == (lhs: AssistantModelOption, rhs: AssistantModelOption) -> Bool {
    lhs.value == rhs.value
  }
}

extension AssistantModelOption {
  static let haiku = AssistantModelOption(
    value: "anthropic/claude-haiku-5.5",
    apiModel: "anthropic/claude-haiku-5.5",
    label: "Claude Haiku 5.5",
    provider: .openRouter,
    description: "Fastest. Good for replies and short messages.",
    requestOptions: [:]
  )

  static let sonnet = AssistantModelOption(
    value: "anthropic/claude-sonnet-5.5",
    apiModel: "anthropic/claude-sonnet-5.5",
    label: "Claude Sonnet 5.5",
    provider: .openRouter,
    description: "Balanced. Better at tasks with several steps.",
    requestOptions: [:]
  )

  static let opus = AssistantModelOption(
    value: "anthropic/claude-opus-5.5",
    apiModel: "anthropic/claude-opus-5.5",
    label: "Claude Opus 5.5",
    provider: .openRouter,
    description: "Most capable, slower and costs more.",
    requestOptions: [:]
  )

  /// The one assistant model that runs with only a Groq key.
  static let gptOss120 = AssistantModelOption(
    value: "groq/openai/gpt-oss-120b",
    apiModel: "openai/gpt-oss-120b",
    label: "GPT OSS 120B",
    provider: .groq,
    description: "Runs on Groq with your Groq key. Fast, less capable than Claude.",
    requestOptions: ["reasoning_effort": "low"]
  )

  static let allOptions = [haiku, sonnet, opus, gptOss120]

  static let defaultWritingValue = haiku.value
  static let defaultAgentValue = sonnet.value

  /// The option for a stored value, when its provider has a key. Otherwise the first option
  /// that does, so a feature keeps working after a key is removed; nil with no usable key.
  static func resolve(
    _ value: String, hasGroqKey: Bool, hasOpenRouterKey: Bool
  ) -> AssistantModelOption? {
    func hasKey(_ option: AssistantModelOption) -> Bool {
      option.provider == .groq ? hasGroqKey : hasOpenRouterKey
    }
    if let stored = allOptions.first(where: { $0.value == value }), hasKey(stored) {
      return stored
    }
    return allOptions.first(where: hasKey)
  }

  /// The most capable model a saved key allows. Used for the occasional heavy job, such as
  /// rewriting a clean-up prompt, where a slower reply does not matter.
  static func mostCapable(hasGroqKey: Bool, hasOpenRouterKey: Bool) -> AssistantModelOption? {
    if hasOpenRouterKey { return opus }
    return hasGroqKey ? gptOss120 : nil
  }
}

extension SettingsManager {
  /// The model and key for an assistant feature, or nil when no provider key is saved.
  func assistantModel(_ value: String) -> (model: AssistantModelOption, apiKey: String)? {
    ensureAPIKeyLoaded()
    guard
      let model = AssistantModelOption.resolve(
        value, hasGroqKey: hasAPIKey, hasOpenRouterKey: hasOpenRouterAPIKey)
    else { return nil }
    return (model, apiKey(for: model.provider))
  }

  /// The model and key for heavy background jobs; see `AssistantModelOption.mostCapable`.
  func mostCapableAssistantModel() -> (model: AssistantModelOption, apiKey: String)? {
    ensureAPIKeyLoaded()
    guard
      let model = AssistantModelOption.mostCapable(
        hasGroqKey: hasAPIKey, hasOpenRouterKey: hasOpenRouterAPIKey)
    else { return nil }
    return (model, apiKey(for: model.provider))
  }
}

/// Raised by assistant features that cannot run or get no usable reply.
enum AssistantError: LocalizedError {
  case noAPIKey
  case emptyReply
  case unreadableReply

  var errorDescription: String? {
    switch self {
    case .noAPIKey:
      return "Add an OpenRouter or Groq API key in Providers settings"
    case .emptyReply:
      return "The model returned nothing"
    case .unreadableReply:
      return "The model's reply could not be read"
    }
  }
}
