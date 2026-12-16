import XCTest

@testable import Echo

final class APICostXCTests: XCTestCase {
  private func json(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object)
  }

  // MARK: - Transcription

  func testGroqChargesAtLeastTenSecondsPerRecording() throws {
    let reply = try json(["text": "Yes.", "duration": 2.4])
    let short = try XCTUnwrap(
      APICost.transcription(
        reply: reply, provider: .groq, model: "whisper-large-v3-turbo", audioSeconds: 2.5))
    XCTAssertEqual(short.cost, 10 / 3_600 * 0.04, accuracy: 1e-9)
    XCTAssertEqual(short.source, .calculated)

    let long = try XCTUnwrap(
      APICost.transcription(
        reply: json(["text": "…", "duration": 1_800]), provider: .groq,
        model: "whisper-large-v3-turbo", audioSeconds: 1_800))
    XCTAssertEqual(long.cost, 0.02, accuracy: 1e-9)
  }

  func testOpenRoutersOwnFigureBeatsTheListPrice() throws {
    let reply = try json(["text": "Yes.", "usage": ["seconds": 8, "cost": 0.000222]])
    let cost = try XCTUnwrap(
      APICost.transcription(
        reply: reply, provider: .openRouter, model: "microsoft/mai-transcribe-2", audioSeconds: 7.2))
    XCTAssertEqual(cost.cost, 0.000222)
    XCTAssertEqual(cost.source, .reported)
  }

  // MARK: - Chat

  func testCachedPromptTokensOnGroqCostHalf() throws {
    let reply = try json([
      "usage": [
        "prompt_tokens": 1_000, "completion_tokens": 100,
        "prompt_tokens_details": ["cached_tokens": 400],
      ]
    ])
    let cost = try XCTUnwrap(
      APICost.chat(reply: reply, purpose: .cleanup, provider: .groq, model: "openai/gpt-oss-20b"))
    // 600 × $0.17, 400 × $0.085 and 100 × $0.36 per million.
    XCTAssertEqual(cost.cost, 0.000172, accuracy: 1e-12)
  }

  func testAnthropicCountsCachedTokensAndSearchesSeparately() throws {
    let reply = try json([
      "stop_reason": "refusal",
      "usage": [
        "input_tokens": 2_000, "cache_read_input_tokens": 10_000, "output_tokens": 500,
        "server_tool_use": ["web_search_requests": 3],
      ],
    ])
    let cost = try XCTUnwrap(
      APICost.chat(reply: reply, purpose: .agent, provider: .anthropic, model: "claude-sonnet-5-5"))
    // $0.004 of input, $0.001 of cached input, $0.005 of output and three searches at a cent.
    XCTAssertEqual(cost.cost, 0.04, accuracy: 1e-12)
  }

  func testHaikuCostsMoreOnceThePromptIsOver100KTokens() throws {
    let price = try XCTUnwrap(TokenPrice.of(model: "claude-haiku-5-5"))
    XCTAssertEqual(price.cost(TokenUsage(input: 100_000)), 0.01, accuracy: 1e-9)
    XCTAssertEqual(price.cost(TokenUsage(input: 60_000, cachedInput: 50_000)), 0.0325, accuracy: 1e-9)
  }

  func testEveryModelEchoOffersHasAPrice() {
    for option in TranscriptionData.modelOptions {
      XCTAssertNotNil(SpeechPrice.of(model: option.value), option.value)
    }
    for option in PostProcessingModelOption.allOptions {
      XCTAssertNotNil(TokenPrice.of(model: option.apiModel), option.apiModel)
    }
    for option in AssistantModelOption.routes {
      XCTAssertNotNil(TokenPrice.of(model: option.apiModel), option.apiModel)
    }
  }

  // MARK: - Which row a cost belongs to

  func testOnlyTheDictationsOwnRequestsAreLinkedToItsRow() throws {
    let reply = try json(["usage": ["prompt_tokens": 500, "completion_tokens": 30]])
    let id = UUID()
    let linked = APICost.$currentHistoryID.withValue(id) {
      [CostPurpose.cleanup, .style].map {
        APICost.chat(reply: reply, purpose: $0, provider: .groq, model: "openai/gpt-oss-20b")?
          .historyID
      }
    }
    XCTAssertEqual(linked, [id, nil])
  }

  // MARK: - Earlier dictations

  private func estimate(
    kind: HistoryKind = .dictation, model: String, cleanup: String? = nil, cleaned: Int? = nil
  ) -> [APICost] {
    CostEstimate(
      historyID: UUID(), timestamp: Date(timeIntervalSince1970: 1_791_000_000), kind: kind,
      duration: 36, transcriptionModel: model, transcriptCharacters: 400, cleanupModel: cleanup,
      cleanedCharacters: cleaned
    ).costs
  }

  func testEarlierDictationsAreEstimatedFromTheirLength() {
    let costs = estimate(
      model: "whisper-large-v3-turbo", cleanup: "openrouter/openai/gpt-oss-20b", cleaned: 360)
    XCTAssertEqual(costs.map(\.purpose), [.transcription, .cleanup])
    XCTAssertEqual(costs.map(\.provider), ["groq", "openRouter"])
    XCTAssertEqual(costs[0].cost, 0.0004, accuracy: 1e-9)
    // 450 + 100 tokens in, 30 + 90 out.
    XCTAssertEqual(costs[1].cost, 0.0001367, accuracy: 1e-12)
    XCTAssertTrue(costs.allSatisfy { $0.source == .estimated && $0.historyID != nil })
  }

  func testLiveDictationsAreEstimatedWithTheirEditing() {
    let costs = estimate(
      model: "elevenlabs/scribe_v3_live", cleanup: LiveTranscriptionConfig.nativeEditingModelID,
      cleaned: 390)
    XCTAssertEqual(costs.map(\.provider), ["elevenlabs", "elevenlabs"])
    XCTAssertEqual(costs[0].cost, 0.0022, accuracy: 1e-9)
    XCTAssertEqual(costs[1].cost, 0.00066, accuracy: 1e-9)
  }

  func testWrittenTextIsNotGivenAnInventedCost() {
    let costs = estimate(
      kind: .compose, model: "microsoft/mai-transcribe-2", cleanup: "anthropic/claude-sonnet-5.5",
      cleaned: 900)
    XCTAssertEqual(costs.map(\.purpose), [.transcription])
    XCTAssertNil(costs[0].historyID)
  }

  // MARK: - Summary

  func testSummaryGroupsSpendingByColumnModelAndUse() {
    let monday = Date(timeIntervalSince1970: 1_796_601_600)
    let tuesday = monday.addingTimeInterval(86_400)
    func cost(_ offset: TimeInterval, _ purpose: CostPurpose, _ model: String, _ amount: Double) -> APICost {
      APICost(
        timestamp: monday.addingTimeInterval(offset), purpose: purpose, provider: "openRouter",
        model: model, cost: amount, source: .reported)
    }
    let summary = CostSummary.make(
      costs: [
        cost(3_600, .transcription, "microsoft/mai-transcribe-2", 0.001),
        cost(3_601, .cleanup, "google/gemini-3.5-flash-lite", 0.0005),
        cost(90_000, .transcription, "microsoft/mai-transcribe-2", 0.002),
        cost(90_100, .compose, "anthropic/claude-sonnet-5.5", 0.03),
        cost(90_200, .draft, "anthropic/claude-sonnet-5.5", 0.01),
      ], dictations: 2, columns: [monday, tuesday], isWeekly: false)

    XCTAssertEqual(summary.total, 0.0435, accuracy: 1e-9)
    XCTAssertEqual(summary.perThousandDictations ?? 0, 1.75, accuracy: 1e-9)
    XCTAssertEqual(summary.groups, [.transcription, .cleanup, .writing])
    XCTAssertEqual(summary.buckets.map(\.start), [monday, monday, tuesday, tuesday])
    XCTAssertEqual(summary.buckets.last?.cost ?? 0, 0.04, accuracy: 1e-9)
    XCTAssertEqual(
      summary.byModel.map(\.key.name),
      ["anthropic/claude-sonnet-5.5", "microsoft/mai-transcribe-2", "google/gemini-3.5-flash-lite"])
    XCTAssertEqual(summary.byModel[0].perThousand, 20, accuracy: 1e-9)
    XCTAssertEqual(summary.byPurpose.map(\.key), [.compose, .draft, .transcription, .cleanup])
  }

  func testAmountsReadAsMoneyAtEveryScale() {
    let amounts = [0, 0.00004, 0.00021, 0.0123, 0.0951, 0.25, 12.5, 1_234.4]
    XCTAssertEqual(
      amounts.map(StatisticsFormat.cost),
      ["$0", "<$0.0001", "$0.00021", "$0.012", "$0.10", "$0.25", "$12.50", "$1,234"])
  }
}
