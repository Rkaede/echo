import Foundation

/// Anthropic's Messages API, for the assistant's Claude models when an Anthropic key is saved.
///
/// The assistant features build their requests in the chat completions shape Groq and
/// OpenRouter take. This turns such a body into a Messages request and the reply back into a
/// `ChatReply`, so the features do not need to know which provider answered.
enum AnthropicMessages {
  static let version = "2026-10-21"

  /// Anthropic's search runs on its side, like the OpenRouter search it stands in for.
  static let webSearchTool: [String: Any] = [
    "type": "web_search_20260318", "name": "web_search", "max_uses": 5,
  ]

  /// Claude thinks before it answers and the thinking counts against `max_tokens`. Callers'
  /// caps are sized for the answer alone, so they are raised to leave room for both.
  static let minimumMaxTokens = 16_000

  // MARK: - Request

  /// A Messages request body. `options` are the model's own fields (its effort); `body` is
  /// what `APIClient.chat` was given.
  static func requestBody(
    model: String, options: [String: Any], body: [String: Any]
  ) -> [String: Any] {
    var payload: [String: Any] = [
      "model": model,
      "max_tokens": max(body["max_tokens"] as? Int ?? 0, minimumMaxTokens),
    ]
    payload.merge(options) { _, option in option }

    var system: [String] = []
    var messages: [[String: Any]] = []
    // The user turn being built. Tool results, and anything the user says straight after
    // them, are one turn here.
    var pending: [[String: Any]] = []
    func endUserTurn() {
      guard !pending.isEmpty else { return }
      if pending.count == 1, let text = pending[0]["text"] as? String {
        messages.append(["role": "user", "content": text])
      } else {
        messages.append(["role": "user", "content": pending])
      }
      pending = []
    }

    for message in body["messages"] as? [[String: Any]] ?? [] {
      let content = message["content"]
      switch message["role"] as? String {
      case "system":
        if let text = content as? String { system.append(text) }
      case "user":
        if let text = content as? String { pending.append(["type": "text", "text": text]) }
      case "tool":
        pending.append([
          "type": "tool_result", "tool_use_id": message["tool_call_id"] as? String ?? "",
          "content": content as? String ?? "",
        ])
      case "assistant":
        endUserTurn()
        // Text Echo wrote, or the blocks of an earlier reply. Those go back exactly as they
        // came: the thinking in them is only valid unchanged.
        if let content, !(content is NSNull) {
          messages.append(["role": "assistant", "content": content])
        }
      default:
        break
      }
    }
    endUserTurn()

    if !system.isEmpty { payload["system"] = system.joined(separator: "\n\n") }
    payload["messages"] = messages
    if let tools = body["tools"] as? [[String: Any]], !tools.isEmpty {
      payload["tools"] = tools.map(translated)
    }
    if let choice = body["tool_choice"] as? String, ["auto", "none"].contains(choice) {
      payload["tool_choice"] = ["type": choice]
    }
    if let container = body["container"] as? String { payload["container"] = container }
    return payload
  }

  private static func translated(_ tool: [String: Any]) -> [String: Any] {
    switch tool["type"] as? String {
    case "function":
      let function = tool["function"] as? [String: Any] ?? [:]
      return [
        "name": function["name"] ?? "",
        "description": function["description"] ?? "",
        "input_schema": function["parameters"] ?? ["type": "object"],
      ]
    case AgentTools.openRouterWebSearch:
      return webSearchTool
    default:
      return tool
    }
  }

  // MARK: - Reply

  static func reply(from data: Data) throws -> ChatReply {
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let blocks = root["content"] as? [[String: Any]]
    else { throw APIError.invalidResponse }

    let stopReason = root["stop_reason"] as? String
    if stopReason == "refusal" { throw AssistantError.declined }

    let toolCalls: [ChatReply.ToolCall] = blocks.compactMap { block in
      guard block["type"] as? String == "tool_use", let id = block["id"] as? String,
        let name = block["name"] as? String
      else { return nil }
      let input = block["input"] as? [String: Any] ?? [:]
      let arguments = (try? JSONSerialization.data(withJSONObject: input))
        .map { String(decoding: $0, as: UTF8.self) }
      return ChatReply.ToolCall(id: id, name: name, arguments: arguments ?? "{}")
    }

    // The answer is the text after the last tool block. Text before a search is the model
    // saying what it is about to do, and citations split the answer over several blocks.
    let passive: Set<String> = ["text", "thinking", "redacted_thinking"]
    let answerStart =
      blocks.lastIndex { !passive.contains($0["type"] as? String ?? "") }.map { $0 + 1 } ?? 0
    let answer = blocks[answerStart...]
      .compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
      .joined()

    return ChatReply(
      content: answer.trimmingCharacters(in: .whitespacesAndNewlines), toolCalls: toolCalls,
      finishReason: stopReason, message: ["role": "assistant", "content": blocks],
      container: (root["container"] as? [String: Any])?["id"] as? String)
  }

  /// The message in an error response, which reads better than the JSON around it.
  static func errorMessage(from data: Data) -> String? {
    let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
    return (root?["error"] as? [String: Any])?["message"] as? String
  }
}
