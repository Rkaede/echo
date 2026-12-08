import XCTest

@testable import Echo

/// Echo's chat requests turned into Anthropic's Messages API, and its replies read back.
final class AnthropicMessagesXCTests: XCTestCase {
  private func request(_ body: [String: Any]) -> [String: Any] {
    AnthropicMessages.requestBody(
      model: "claude-sonnet-5-5", options: ["output_config": ["effort": "medium"]], body: body)
  }

  private func reply(_ json: String) throws -> ChatReply {
    try AnthropicMessages.reply(from: Data(json.utf8))
  }

  // MARK: - Requests

  func testASimpleRequestLiftsTheSystemMessageAndLeavesRoomToThink() {
    let body = request([
      "messages": [
        ["role": "system", "content": "Write the reply."],
        ["role": "user", "content": "Tell Priya I'm running ten minutes late."],
      ],
      "max_tokens": 2_000,
    ])

    XCTAssertEqual(body["model"] as? String, "claude-sonnet-5-5")
    XCTAssertEqual(body["system"] as? String, "Write the reply.")
    XCTAssertEqual(body["max_tokens"] as? Int, AnthropicMessages.minimumMaxTokens)
    XCTAssertEqual((body["output_config"] as? [String: String])?["effort"], "medium")
    let messages = body["messages"] as? [[String: Any]]
    XCTAssertEqual(messages?.count, 1)
    XCTAssertEqual(messages?.first?["role"] as? String, "user")
    XCTAssertEqual(
      messages?.first?["content"] as? String, "Tell Priya I'm running ten minutes late.")
    XCTAssertNil(body["tools"])
    XCTAssertNil(body["stream"])
  }

  func testAnAgentTurnKeepsTheReplyBlocksAndGroupsToolResults() throws {
    // What the model sent last turn: thinking, then two tool calls.
    let earlier: [[String: Any]] = [
      ["type": "thinking", "thinking": "", "signature": "sig-1"],
      ["type": "tool_use", "id": "toolu_1", "name": "fetch_url", "input": ["url": "https://a.example"]],
      ["type": "tool_use", "id": "toolu_2", "name": "fetch_url", "input": ["url": "https://b.example"]],
    ]
    let body = request([
      "messages": [
        ["role": "system", "content": "You are Echo's background agent."],
        ["role": "user", "content": "<task>\nCompare the two pages\n</task>"],
        ["role": "assistant", "content": earlier],
        ["role": "tool", "tool_call_id": "toolu_1", "content": "Page A"],
        ["role": "tool", "tool_call_id": "toolu_2", "content": "Page B"],
        ["role": "user", "content": "You are out of steps."],
      ],
      "tool_choice": "none",
      "container": "container_123",
    ])

    let messages = try XCTUnwrap(body["messages"] as? [[String: Any]])
    XCTAssertEqual(messages.map { $0["role"] as? String }, ["user", "assistant", "user"])

    // The thinking block goes back untouched: it is only valid unchanged.
    let echoed = try XCTUnwrap(messages[1]["content"] as? [[String: Any]])
    XCTAssertEqual(echoed.count, 3)
    XCTAssertEqual(echoed[0]["signature"] as? String, "sig-1")

    // Both results, then what the user said next, are one turn.
    let turn = try XCTUnwrap(messages[2]["content"] as? [[String: Any]])
    XCTAssertEqual(turn.map { $0["type"] as? String }, ["tool_result", "tool_result", "text"])
    XCTAssertEqual(turn[0]["tool_use_id"] as? String, "toolu_1")
    XCTAssertEqual(turn[1]["content"] as? String, "Page B")
    XCTAssertEqual(turn[2]["text"] as? String, "You are out of steps.")

    XCTAssertEqual((body["tool_choice"] as? [String: String])?["type"], "none")
    XCTAssertEqual(body["container"] as? String, "container_123")
  }

  func testToolsAreRewrittenAndSearchBecomesAnthropics() throws {
    let parameters: [String: Any] = [
      "type": "object", "properties": ["url": ["type": "string"]], "required": ["url"],
      "additionalProperties": false,
    ]
    let body = request([
      "messages": [["role": "user", "content": "Find it"]],
      "tools": [
        ["type": AgentTools.openRouterWebSearch, "parameters": ["max_results": 5]],
        [
          "type": "function",
          "function": [
            "name": "fetch_url", "description": "Fetch a public web page.",
            "parameters": parameters,
          ],
        ],
      ],
    ])

    let tools = try XCTUnwrap(body["tools"] as? [[String: Any]])
    XCTAssertEqual(tools.count, 2)
    XCTAssertEqual(tools[0]["type"] as? String, "web_search_20260318")
    XCTAssertEqual(tools[0]["name"] as? String, "web_search")
    XCTAssertEqual(tools[1]["name"] as? String, "fetch_url")
    XCTAssertEqual(tools[1]["description"] as? String, "Fetch a public web page.")
    XCTAssertEqual((tools[1]["input_schema"] as? [String: Any])?["required"] as? [String], ["url"])
    XCTAssertNil(tools[1]["type"])
    XCTAssertNil(tools[1]["function"])
  }

  // MARK: - Replies

  func testAToolCallIsReadWithItsArguments() throws {
    let reply = try reply(
      """
      {"stop_reason": "tool_use", "content": [
        {"type": "thinking", "thinking": "", "signature": "sig"},
        {"type": "text", "text": "Let me read that page."},
        {"type": "tool_use", "id": "toolu_9", "name": "fetch_url",
         "input": {"url": "https://example.com/fares"}}
      ]}
      """)

    XCTAssertEqual(reply.toolCalls.count, 1)
    XCTAssertEqual(reply.toolCalls.first?.id, "toolu_9")
    XCTAssertEqual(reply.toolCalls.first?.name, "fetch_url")
    XCTAssertEqual(
      reply.toolCalls.first?.parsedArguments["url"] as? String, "https://example.com/fares")
    XCTAssertEqual(reply.finishReason, "tool_use")
    // The whole turn is kept to send back, thinking included.
    XCTAssertEqual((reply.message["content"] as? [[String: Any]])?.count, 3)
    XCTAssertEqual(reply.message["role"] as? String, "assistant")
  }

  func testTheAnswerIsTheTextAfterASearch() throws {
    let reply = try reply(
      """
      {"stop_reason": "end_turn", "container": {"id": "container_abc"}, "content": [
        {"type": "text", "text": "I'll look that up."},
        {"type": "server_tool_use", "id": "srvtoolu_1", "name": "web_search",
         "input": {"query": "direct flights to Lisbon"}},
        {"type": "web_search_tool_result", "tool_use_id": "srvtoolu_1", "content": []},
        {"type": "text", "text": "Cheapest direct flight: TAP at 06:40, "},
        {"type": "text", "text": "£84.", "citations": [{"type": "web_search_result_location"}]}
      ]}
      """)

    XCTAssertEqual(reply.content, "Cheapest direct flight: TAP at 06:40, £84.")
    XCTAssertTrue(reply.toolCalls.isEmpty)
    XCTAssertEqual(reply.container, "container_abc")
  }

  func testAPausedSearchIsReportedSoTheAgentCanCarryOn() throws {
    let reply = try reply(
      """
      {"stop_reason": "pause_turn", "content": [
        {"type": "server_tool_use", "id": "srvtoolu_2", "name": "web_search", "input": {}}
      ]}
      """)

    XCTAssertEqual(reply.finishReason, "pause_turn")
    XCTAssertTrue(reply.content.isEmpty)
    XCTAssertTrue(reply.toolCalls.isEmpty)
  }

  func testARefusalIsAnErrorNotAnEmptyReply() {
    XCTAssertThrowsError(
      try reply(#"{"stop_reason": "refusal", "content": []}"#)
    ) { error in
      XCTAssertEqual(error as? AssistantError, .declined)
    }
  }

  func testAnErrorResponseGivesItsMessage() {
    let body = Data(
      #"""
      {"type": "error", "error": {"type": "invalid_request_error",
       "message": "Your credit balance is too low to access the Anthropic API."}}
      """#.utf8)
    XCTAssertEqual(
      AnthropicMessages.errorMessage(from: body),
      "Your credit balance is too low to access the Anthropic API.")
    XCTAssertNil(AnthropicMessages.errorMessage(from: Data("Bad gateway".utf8)))
  }
}

/// Which provider an assistant model is called through, given the keys that are saved.
final class AssistantModelRouteXCTests: XCTestCase {
  func testClaudeUsesAnAnthropicKeyBeforeOpenRouter() {
    let both = AssistantModelOption.resolve(
      AssistantModelOption.sonnet.value, keys: [.anthropic, .openRouter, .groq])
    XCTAssertEqual(both?.provider, .anthropic)
    XCTAssertEqual(both?.apiModel, "claude-sonnet-5-5")
    // The stored value is the same either way, so History and settings do not change.
    XCTAssertEqual(both?.value, AssistantModelOption.sonnet.value)

    let openRouterOnly = AssistantModelOption.resolve(
      AssistantModelOption.sonnet.value, keys: [.openRouter])
    XCTAssertEqual(openRouterOnly?.provider, .openRouter)
    XCTAssertEqual(openRouterOnly?.apiModel, "anthropic/claude-sonnet-5.5")
  }

  func testAModelNoKeyReachesFallsBackToOneThatWorks() {
    // Claude chosen, but only a Groq key is saved.
    XCTAssertNil(AssistantModelOption.route(AssistantModelOption.haiku.value, keys: [.groq]))
    XCTAssertEqual(
      AssistantModelOption.resolve(AssistantModelOption.haiku.value, keys: [.groq])?.value,
      AssistantModelOption.gptOss120.value)

    // GPT OSS chosen, but the Groq key was removed and an Anthropic one is saved.
    XCTAssertEqual(
      AssistantModelOption.resolve(AssistantModelOption.gptOss120.value, keys: [.anthropic])?
        .provider, .anthropic)

    XCTAssertNil(AssistantModelOption.resolve(AssistantModelOption.haiku.value, keys: []))
  }

  func testHeavyJobsUseTheBestModelAKeyAllows() {
    XCTAssertEqual(AssistantModelOption.mostCapable(keys: [.anthropic, .groq])?.apiModel, "claude-opus-5-5")
    XCTAssertEqual(
      AssistantModelOption.mostCapable(keys: [.openRouter])?.apiModel, "anthropic/claude-opus-5.5")
    XCTAssertEqual(
      AssistantModelOption.mostCapable(keys: [.groq])?.value, AssistantModelOption.gptOss120.value)
    XCTAssertNil(AssistantModelOption.mostCapable(keys: []))
  }

  func testEveryMenuEntryHasARoute() {
    for option in AssistantModelOption.allOptions {
      XCTAssertFalse(AssistantModelOption.providers(for: option.value).isEmpty, option.label)
    }
    XCTAssertEqual(
      AssistantModelOption.providers(for: AssistantModelOption.haiku.value),
      [.anthropic, .openRouter])
  }
}
