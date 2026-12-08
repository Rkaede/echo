import Foundation

/// A model for the work clean-up models are too small for: writing on the user's behalf,
/// running agent tasks, and rewriting clean-up prompts. Clean-up itself stays on the fast
/// models in `PostProcessingModelOption`.
///
/// One of these is a model on one provider. Claude is on two, so it has two; see `routes`.
struct AssistantModelOption: Identifiable, Equatable {
  var id: String { value }
  /// Stored identifier for settings and history.
  let value: String
  /// Model identifier sent to the provider.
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

  /// One entry per model, for menus.
  static let allOptions = [haiku, sonnet, opus, gptOss120]

  /// Every way to reach each model, in the order they are tried. Claude on Anthropic's own
  /// API comes first, so a saved Anthropic key (and the API credits in a Claude plan) is used
  /// before OpenRouter. Both routes share a `value`: settings and History name the model, not
  /// who served it.
  ///
  /// Claude always thinks before it answers on Anthropic's API, and effort sets how much:
  /// low keeps writing quick, and the larger models get more for the jobs they are picked for.
  static let routes =
    [
      haiku.onAnthropic("claude-haiku-5-5", effort: "low"),
      sonnet.onAnthropic("claude-sonnet-5-5", effort: "medium"),
      opus.onAnthropic("claude-opus-5-5", effort: "high"),
    ] + allOptions

  private func onAnthropic(_ apiModel: String, effort: String) -> AssistantModelOption {
    AssistantModelOption(
      value: value, apiModel: apiModel, label: label, provider: .anthropic,
      description: description, requestOptions: ["output_config": ["effort": effort]])
  }

  static let defaultWritingValue = haiku.value
  static let defaultAgentValue = sonnet.value

  /// How a model is reached with these keys, or nil when none of them reaches it.
  static func route(_ value: String, keys: Set<APIProvider>) -> AssistantModelOption? {
    routes.first { $0.value == value && keys.contains($0.provider) }
  }

  /// The providers that offer a model, the preferred one first.
  static func providers(for value: String) -> [APIProvider] {
    routes.filter { $0.value == value }.map(\.provider)
  }

  /// The model for a stored value, when a saved key reaches it. Otherwise the first model one
  /// does reach, so a feature keeps working after a key is removed; nil with no usable key.
  static func resolve(_ value: String, keys: Set<APIProvider>) -> AssistantModelOption? {
    route(value, keys: keys) ?? routes.first { keys.contains($0.provider) }
  }

  /// The most capable model a saved key allows. Used for the occasional heavy job, such as
  /// rewriting a clean-up prompt, where a slower reply does not matter.
  static func mostCapable(keys: Set<APIProvider>) -> AssistantModelOption? {
    resolve(opus.value, keys: keys)
  }
}

extension SettingsManager {
  /// The model and key for an assistant feature, or nil when no provider key is saved.
  func assistantModel(_ value: String) -> (model: AssistantModelOption, apiKey: String)? {
    guard let model = AssistantModelOption.resolve(value, keys: providersWithKeys) else {
      return nil
    }
    return (model, apiKey(for: model.provider))
  }

  /// The model and key for heavy background jobs; see `AssistantModelOption.mostCapable`.
  func mostCapableAssistantModel() -> (model: AssistantModelOption, apiKey: String)? {
    guard let model = AssistantModelOption.mostCapable(keys: providersWithKeys) else {
      return nil
    }
    return (model, apiKey(for: model.provider))
  }
}

/// Raised by assistant features that cannot run or get no usable reply.
enum AssistantError: LocalizedError {
  case noAPIKey
  case emptyReply
  case unreadableReply
  case declined

  var errorDescription: String? {
    switch self {
    case .noAPIKey:
      return "Add an Anthropic, OpenRouter or Groq API key in Providers settings"
    case .emptyReply:
      return "The model returned nothing"
    case .unreadableReply:
      return "The model's reply could not be read"
    case .declined:
      return "The model declined this request"
    }
  }
}
