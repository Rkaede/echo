import Foundation

/// The API service a model is called through.
///
/// Groq and OpenRouter speak the OpenAI-compatible protocol, so their request shapes are
/// shared; only the base URL, the key and a few provider-specific fields differ. Anthropic
/// has its own Messages API and no speech-to-text, so it serves the assistant models only
/// (see `AnthropicMessages`).
enum APIProvider: String, Codable, CaseIterable, Identifiable {
  case groq
  case openRouter
  case anthropic

  var id: String { rawValue }

  var displayName: String {
    switch self {
    case .groq: return "Groq"
    case .openRouter: return "OpenRouter"
    case .anthropic: return "Anthropic"
    }
  }

  /// Nil for Anthropic, which has no speech-to-text.
  var transcriptionURL: URL? {
    switch self {
    case .groq: return URL(string: "https://api.groq.com/openai/v1/audio/transcriptions")
    case .openRouter: return URL(string: "https://openrouter.ai/api/v1/audio/transcriptions")
    case .anthropic: return nil
    }
  }

  /// Chat completions for Groq and OpenRouter; the Messages API for Anthropic.
  var chatURL: URL {
    switch self {
    case .groq: return URL(string: "https://api.groq.com/openai/v1/chat/completions")!
    case .openRouter: return URL(string: "https://openrouter.ai/api/v1/chat/completions")!
    case .anthropic: return URL(string: "https://api.anthropic.com/v1/messages")!
    }
  }

  /// The header that carries the key.
  func authorizationHeader(_ apiKey: String) -> (field: String, value: String) {
    switch self {
    case .groq, .openRouter: return ("Authorization", "Bearer \(apiKey)")
    case .anthropic: return ("x-api-key", apiKey)
    }
  }

  /// Headers sent with every request: OpenRouter's app attribution, Anthropic's API version.
  var additionalHeaders: [String: String] {
    switch self {
    case .groq: return [:]
    case .openRouter: return ["X-Title": "Echo"]
    case .anthropic: return ["anthropic-version": AnthropicMessages.version]
    }
  }

  var missingKeyMessage: String {
    "Please add your \(displayName) API key in Settings"
  }

  /// Basic format check used during onboarding before the first request.
  func isValidKeyFormat(_ key: String) -> Bool {
    let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
    switch self {
    case .groq:
      return trimmed.count == Constants.API.groqAPIKeyLength
    case .openRouter:
      return trimmed.hasPrefix("sk-or-") && trimmed.count >= 20
    case .anthropic:
      return trimmed.hasPrefix("sk-ant-") && trimmed.count >= 20
    }
  }
}
