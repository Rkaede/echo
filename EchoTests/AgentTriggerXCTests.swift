import XCTest

@testable import Echo

final class AgentTriggerXCTests: XCTestCase {
  private let keyword = AgentTrigger.defaultKeyword

  func testTheTaskIsWhatFollowsTheKeyword() {
    XCTAssertEqual(
      AgentTrigger.task(
        in: "Hey Echo, find the cheapest direct flight to Lisbon next Friday.", keyword: keyword),
      "find the cheapest direct flight to Lisbon next Friday")
  }

  func testAMisheardKeywordStillCounts() {
    XCTAssertEqual(
      AgentTrigger.task(in: "hey eko what's the capital of Peru", keyword: keyword),
      "what's the capital of Peru")
    XCTAssertEqual(
      AgentTrigger.task(in: "Hey, Ecco: summarise this page", keyword: keyword),
      "summarise this page")
    XCTAssertEqual(AgentTrigger.task(in: "Hey Ekko, stop", keyword: keyword), "stop")
  }

  func testTheKeywordAloneIsAnEmptyTask() {
    XCTAssertEqual(AgentTrigger.task(in: "Hey, Echo.", keyword: keyword), "")
  }

  func testOrdinaryDictationIsNotATask() {
    for dictation in [
      "I said hey Echo to test it",
      "Hey Emma, are you free on Thursday?",
      "Hey each of you should have the invite by now",
      "Echo",
      "",
    ] {
      XCTAssertNil(AgentTrigger.task(in: dictation, keyword: keyword), dictation)
    }
  }

  func testACustomKeyword() {
    XCTAssertEqual(
      AgentTrigger.task(in: "Computer, open the pull request list", keyword: "computer"),
      "open the pull request list")
    XCTAssertNil(AgentTrigger.task(in: "Hey Echo, open the list", keyword: "computer"))
  }

  func testAnEmptyKeywordNeverMatches() {
    XCTAssertNil(AgentTrigger.task(in: "find me a flight", keyword: "  "))
  }

  func testOnlyKeywordsLongEnoughToBeDeliberateAreUsable() {
    XCTAssertTrue(AgentTrigger.isUsable("Hey Echo"))
    XCTAssertTrue(AgentTrigger.isUsable("Jarvis"))
    XCTAssertFalse(AgentTrigger.isUsable("Go"))
    XCTAssertFalse(AgentTrigger.isUsable(""))
    XCTAssertFalse(AgentTrigger.isUsable("one two three four five"))
  }
}

final class DictationRouteXCTests: XCTestCase {
  private func route(
    _ transcript: String, notes: Bool = false, draft: Bool = false,
    keyword: String? = AgentTrigger.defaultKeyword, mode: ProfileMode = .dictate
  ) -> DictationRoute {
    DictationRoute.decide(
      transcript: transcript, notesModeActive: notes, draftShowing: draft, agentKeyword: keyword,
      profileMode: mode)
  }

  func testOrdinaryDictationFollowsTheProfile() {
    XCTAssertEqual(route("Let's move the stand-up to ten."), .dictate)
    XCTAssertEqual(route("Tell her Thursday works but push it to three.", mode: .compose), .compose)
  }

  func testTheKeywordStartsAnAgentWhateverTheProfile() {
    XCTAssertEqual(
      route("Hey Echo, what time is it in Tokyo?", mode: .compose),
      .agent(task: "what time is it in Tokyo"))
  }

  func testTheKeywordIsPlainDictationWhileAgentsAreOff() {
    XCTAssertEqual(route("Hey Echo, what time is it in Tokyo?", keyword: nil), .dictate)
  }

  func testNotesModeAndAShowingDraftComeBeforeTheKeyword() {
    XCTAssertEqual(route("Hey Echo, shorter", draft: true), .steer)
    XCTAssertEqual(route("Hey Echo, shorter", notes: true, draft: true), .notes)
  }

  func testOnlyDictationsThatProducedSomethingGetAHistoryRow() {
    XCTAssertEqual(DictationRoute.dictate.historyKind, .dictation)
    XCTAssertEqual(DictationRoute.compose.historyKind, .compose)
    XCTAssertEqual(DictationRoute.agent(task: "find a flight").historyKind, .agent)
    XCTAssertNil(DictationRoute.agent(task: "").historyKind)
    XCTAssertNil(DictationRoute.steer.historyKind)
  }
}
