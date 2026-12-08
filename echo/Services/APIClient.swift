import Foundation

/// Client for the OpenAI-compatible endpoints on Groq and OpenRouter, and for Anthropic's
/// Messages API (assistant models only).
class APIClient {
  static let shared = APIClient()

  private init() {}

  func transcribeAudio(
    fileURL: URL,
    apiKey: String,
    model: String,
    provider: APIProvider = .groq,
    extraFields: [String: String] = [:],
    timeout: TimeInterval? = nil
  ) async throws -> TranscriptionResultWithTiming {
    guard let url = provider.transcriptionURL else { throw APIError.invalidURL }
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    for (header, value) in provider.additionalHeaders {
      request.setValue(value, forHTTPHeaderField: header)
    }
    if let timeout {
      request.timeoutInterval = timeout
    }

    let builder = MultipartFormDataBuilder()
    request.setValue(builder.contentType, forHTTPHeaderField: "Content-Type")

    let audioData = try Data(contentsOf: fileURL)
    builder.addFileField(
      name: "file", filename: "recording.wav", contentType: "audio/wav", data: audioData)
    for (name, value) in Self.transcriptionFields(
      model: model, provider: provider, extraFields: extraFields)
    {
      builder.addTextField(name: name, value: value)
    }

    request.httpBody = builder.build()

    // Create timing session delegate
    let timingDelegate = TimingSessionDelegate()

    // Create URLSession with timing delegate
    let session = URLSession(configuration: .default, delegate: timingDelegate, delegateQueue: nil)

    // Ensure session is invalidated after use to prevent memory leaks
    defer {
      session.finishTasksAndInvalidate()
    }

    let (data, response) = try await session.data(for: request)

    guard let httpResponse = response as? HTTPURLResponse else {
      throw APIError.invalidResponse
    }

    guard httpResponse.statusCode == 200 else {
      let errorMessage = String(data: data, encoding: .utf8) ?? "Unknown error"
      throw APIError.httpError(statusCode: httpResponse.statusCode, message: errorMessage)
    }

    let result = try JSONDecoder().decode(TranscriptionResult.self, from: data)

    // Return result with timing data
    return TranscriptionResultWithTiming(
      result: result,
      uploadTime: timingDelegate.uploadTime,
      downloadTime: timingDelegate.downloadTime,
      totalNetworkTime: timingDelegate.totalNetworkTime
    )
  }

  func postProcessText(
    messages: [ChatMessage],
    apiKey: String,
    model: String,
    provider: APIProvider = .groq,
    requestOptions: [String: Any] = [:]
  ) async throws -> String {
    var request = URLRequest(url: provider.chatURL)
    request.httpMethod = "POST"
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (header, value) in provider.additionalHeaders {
      request.setValue(value, forHTTPHeaderField: header)
    }
    request.httpBody = try JSONSerialization.data(
      withJSONObject: Self.chatRequestBody(
        model: model, messages: messages, requestOptions: requestOptions))

    let (data, response) = try await URLSession.shared.data(for: request)

    guard let httpResponse = response as? HTTPURLResponse else {
      throw APIError.invalidResponse
    }

    guard httpResponse.statusCode == 200 else {
      let errorMessage = String(data: data, encoding: .utf8) ?? "Unknown error"
      throw APIError.httpError(statusCode: httpResponse.statusCode, message: errorMessage)
    }

    return try Self.chatContent(from: data)
  }

  /// A chat completion with free-form messages, for the assistant features: tool calls, tool
  /// results and JSON replies, which `ChatMessage` cannot express. `body` holds every request
  /// field but the model (`messages`, and `tools`, `response_format` or `max_tokens` as needed).
  func chat(
    model: AssistantModelOption,
    apiKey: String,
    body: [String: Any],
    timeout: TimeInterval = 120
  ) async throws -> ChatReply {
    let isAnthropic = model.provider == .anthropic
    var request = URLRequest(url: model.provider.chatURL)
    request.httpMethod = "POST"
    request.timeoutInterval = timeout
    let authorization = model.provider.authorizationHeader(apiKey)
    request.setValue(authorization.value, forHTTPHeaderField: authorization.field)
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (header, value) in model.provider.additionalHeaders {
      request.setValue(value, forHTTPHeaderField: header)
    }
    if isAnthropic {
      // Sorted keys, so a conversation's earlier turns are written the same way each time
      // they are sent back.
      request.httpBody = try JSONSerialization.data(
        withJSONObject: AnthropicMessages.requestBody(
          model: model.apiModel, options: model.requestOptions, body: body),
        options: [.sortedKeys])
    } else {
      var payload: [String: Any] = ["model": model.apiModel, "stream": false]
      payload.merge(model.requestOptions) { _, option in option }
      payload.merge(body) { _, field in field }
      request.httpBody = try JSONSerialization.data(withJSONObject: payload)
    }

    let (data, response) = try await URLSession.shared.data(for: request)
    guard let httpResponse = response as? HTTPURLResponse else {
      throw APIError.invalidResponse
    }
    guard httpResponse.statusCode == 200 else {
      let errorMessage =
        (isAnthropic ? AnthropicMessages.errorMessage(from: data) : nil)
        ?? String(data: data, encoding: .utf8) ?? "Unknown error"
      throw APIError.httpError(statusCode: httpResponse.statusCode, message: errorMessage)
    }
    return isAnthropic ? try AnthropicMessages.reply(from: data) : try ChatReply(responseBody: data)
  }

  /// The reply text from a chat completion response body.
  static func chatContent(from data: Data) throws -> String {
    let chatResponse = try JSONDecoder().decode(ChatCompletionResponse.self, from: data)

    guard let firstChoice = chatResponse.choices.first else {
      throw APIError.invalidResponse
    }

    // Hitting max_tokens returns the text so far. Pasting it would silently drop the end
    // of the dictation, so report it and let the caller use the raw transcript.
    if firstChoice.finishReason == "length" {
      throw PostProcessingError.truncated
    }
    return firstChoice.message.content.trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// Text fields for a transcription request, in the order they are sent. Groq's
  /// `verbose_json` adds the segment confidence `SpeechGate` uses. OpenRouter requests send
  /// only the fields Echo's benchmark used, and its plain JSON response carries the text.
  static func transcriptionFields(
    model: String, provider: APIProvider, extraFields: [String: String]
  ) -> [(name: String, value: String)] {
    var fields: [(name: String, value: String)] = [("model", model)]
    if provider == .groq {
      fields.append(("response_format", "verbose_json"))
    }
    fields += extraFields.sorted { $0.key < $1.key }.map { (name: $0.key, value: $0.value) }
    return fields
  }

  /// JSON body for a chat completion. Built as a dictionary so provider-specific fields
  /// (Groq's `reasoning_effort`, OpenRouter's `reasoning` and `provider`) can be merged in.
  static func chatRequestBody(
    model: String, messages: [ChatMessage], requestOptions: [String: Any]
  ) -> [String: Any] {
    var body: [String: Any] = [
      "model": model,
      "messages": messages.map { ["role": $0.role, "content": $0.content] },
      // A cap, not a target: reasoning models spend part of it before the text. Long
      // transcripts are cleaned up in chunks, so each request stays well under it.
      "max_tokens": 2048,
      "stream": false,
      // No temperature by default: Google has deprecated it for Gemini 3.5 models. Models
      // that need one set it in their request options.
    ]
    body.merge(requestOptions) { _, option in option }
    return body
  }
}

/// The first choice of a chat completion: its text, and any tools the model asked to run.
struct ChatReply {
  struct ToolCall: Equatable {
    let id: String
    let name: String
    /// The arguments as the model wrote them: a JSON object, in a string.
    let arguments: String

    /// The arguments as a dictionary. Empty when the model sent none or they do not parse.
    var parsedArguments: [String: Any] {
      guard let data = arguments.data(using: .utf8),
        let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      else { return [:] }
      return object
    }
  }

  let content: String
  let toolCalls: [ToolCall]
  /// `finish_reason`, or Anthropic's `stop_reason`.
  let finishReason: String?
  /// The assistant message as received, to append to the conversation before tool results.
  let message: [String: Any]
  /// Anthropic only: the container its search ran in, to name in the task's later requests.
  var container: String? = nil

  /// The JSON object in the reply. Models asked for JSON sometimes wrap it in a code fence
  /// or a sentence, so this reads from the first `{` to the last `}`.
  func jsonObject() -> [String: Any]? {
    guard let start = content.firstIndex(of: "{"), let end = content.lastIndex(of: "}"),
      start < end,
      let data = String(content[start...end]).data(using: .utf8)
    else { return nil }
    return try? JSONSerialization.jsonObject(with: data) as? [String: Any]
  }
}

extension ChatReply {
  /// A chat completion response from Groq or OpenRouter.
  init(responseBody data: Data) throws {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let choice = (root["choices"] as? [[String: Any]])?.first,
      let message = choice["message"] as? [String: Any]
    else { throw APIError.invalidResponse }

    let toolCalls: [ToolCall] = (message["tool_calls"] as? [[String: Any]] ?? []).compactMap {
      call in
      guard let id = call["id"] as? String,
        let function = call["function"] as? [String: Any],
        let name = function["name"] as? String
      else { return nil }
      return ToolCall(id: id, name: name, arguments: function["arguments"] as? String ?? "{}")
    }
    self.init(
      content: (message["content"] as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines),
      toolCalls: toolCalls, finishReason: choice["finish_reason"] as? String, message: message)
  }
}

struct TranscriptionResultWithTiming {
  let result: TranscriptionResult
  let uploadTime: TimeInterval
  let downloadTime: TimeInterval
  let totalNetworkTime: TimeInterval
}

class TimingSessionDelegate: NSObject, URLSessionDataDelegate {
  private var requestStartTime: Date?
  private var uploadStartTime: Date?
  private var uploadEndTime: Date?
  private var downloadStartTime: Date?
  private var downloadEndTime: Date?

  var uploadTime: TimeInterval = 0
  var downloadTime: TimeInterval = 0
  var totalNetworkTime: TimeInterval = 0

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
    totalBytesSent: Int64, totalBytesExpectedToSend: Int64
  ) {
    if uploadStartTime == nil {
      uploadStartTime = Date()
      requestStartTime = requestStartTime ?? Date()
    }
  }

  func urlSession(
    _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
  ) {
    uploadEndTime = Date()
    downloadStartTime = Date()

    if let uploadStart = uploadStartTime, let uploadEnd = uploadEndTime {
      uploadTime = uploadEnd.timeIntervalSince(uploadStart)
    }

    completionHandler(.allow)
  }

  func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
    if downloadEndTime == nil {
      downloadEndTime = Date()
      if let downloadStart = downloadStartTime, let downloadEnd = downloadEndTime {
        downloadTime = downloadEnd.timeIntervalSince(downloadStart)
      }
    }
  }

  func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
    downloadEndTime = downloadEndTime ?? Date()

    if let downloadStart = downloadStartTime, let downloadEnd = downloadEndTime {
      downloadTime = downloadEnd.timeIntervalSince(downloadStart)
    }

    if let requestStart = requestStartTime, let downloadEnd = downloadEndTime {
      totalNetworkTime = downloadEnd.timeIntervalSince(requestStart)
    }
  }
}

enum APIError: LocalizedError {
  case invalidURL
  case invalidResponse
  case httpError(statusCode: Int, message: String)

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      return "Invalid API URL"
    case .invalidResponse:
      return "Invalid response from server"
    case .httpError(let statusCode, let message):
      return "HTTP Error \(statusCode): \(message)"
    }
  }
}
