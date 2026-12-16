import Foundation

/// The services Echo holds a key for, as Settings › Providers lists them.
enum APIKeyService: String, CaseIterable {
  case openRouter
  case groq
  case elevenLabs
  case anthropic

  var displayName: String {
    switch self {
    case .openRouter: return APIProvider.openRouter.displayName
    case .groq: return APIProvider.groq.displayName
    case .elevenLabs: return "ElevenLabs"
    case .anthropic: return APIProvider.anthropic.displayName
    }
  }
}

/// Asks a service whether it accepts a key, with a read that costs nothing.
enum APIKeyChecker {
  enum Result: Equatable {
    case valid
    case rejected(String)
    /// The service could not be asked, so this says nothing about the key.
    case unknown(String)
  }

  private static let timeout: TimeInterval = 15

  static func check(
    _ key: String, for service: APIKeyService, session: URLSession = APIClient.shared.session
  ) async -> Result {
    do {
      let (data, response) = try await session.data(for: request(key, for: service))
      guard let status = (response as? HTTPURLResponse)?.statusCode else {
        return .unknown("Unexpected reply from \(service.displayName)")
      }
      return result(status: status, body: data, service: service)
    } catch {
      return .unknown("Could not reach \(service.displayName)")
    }
  }

  static func request(_ key: String, for service: APIKeyService) -> URLRequest {
    let url: URL
    let headers: [String: String]
    switch service {
    case .openRouter:
      // OpenRouter lists its models to anyone, so only a read of the key itself proves it.
      url = URL(string: "https://openrouter.ai/api/v1/key")!
      headers = ["Authorization": "Bearer \(key)"]
    case .groq:
      url = URL(string: "https://api.groq.com/openai/v1/models")!
      headers = ["Authorization": "Bearer \(key)"]
    case .elevenLabs:
      url = URL(string: "https://api.elevenlabs.io/v1/user")!
      headers = ["xi-api-key": key]
    case .anthropic:
      url = URL(string: "https://api.anthropic.com/v1/models?limit=1")!
      headers = ["x-api-key": key, "anthropic-version": AnthropicMessages.version]
    }
    var request = URLRequest(url: url, timeoutInterval: timeout)
    for (field, value) in headers { request.setValue(value, forHTTPHeaderField: field) }
    return request
  }

  static func result(status: Int, body: Data, service: APIKeyService) -> Result {
    switch status {
    case 200..<300:
      return .valid
    case 401 where isMissingPermission(body):
      // An ElevenLabs key limited to some endpoints may not read the account. Being told so
      // means the key itself was accepted.
      return .valid
    case 401:
      return .rejected("\(service.displayName) did not accept this key")
    case 403:
      return .rejected("\(service.displayName) does not allow this key here")
    default:
      return .unknown("\(service.displayName) could not check the key (error \(status))")
    }
  }

  private static func isMissingPermission(_ body: Data) -> Bool {
    struct Reply: Decodable {
      struct Detail: Decodable { let status: String? }
      let detail: Detail
    }
    let reply = try? JSONDecoder().decode(Reply.self, from: body)
    return reply?.detail.status == "missing_permissions"
  }
}
