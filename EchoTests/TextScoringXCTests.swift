import XCTest

@testable import Echo

final class TextScoringXCTests: XCTestCase {
  func testPunctuationMarksCountAsWords() {
    XCTAssertEqual(
      TextScoring.tokens("Hi Priya, can we move it to 3pm?"),
      ["Hi", "Priya", ",", "can", "we", "move", "it", "to", "3pm", "?"])
  }

  func testApostrophesAndVersionNumbersStayInOneWord() {
    XCTAssertEqual(
      TextScoring.tokens("Ship v2.1 today. Don't wait."),
      ["Ship", "v2.1", "today", ".", "Don't", "wait", "."])
  }

  func testAMisspeltNameAndAMissingFullStopAreTwoErrors() {
    let result = TextScoring.wordErrors(
      reference: "Thanks, Priya. See you Thursday.", hypothesis: "Thanks, Preya. See you Thursday")

    XCTAssertEqual(result.errors, 2)
    XCTAssertEqual(result.words, 8)
  }

  func testCaseCountsAsAnError() {
    XCTAssertEqual(
      TextScoring.wordErrors(reference: "Open Claude Code", hypothesis: "Open claude code").errors, 2)
  }

  func testRateAgainstAnEmptyReference() {
    XCTAssertEqual(TextScoring.wordErrorRate(reference: "", hypothesis: ""), 0)
    XCTAssertEqual(TextScoring.wordErrorRate(reference: "", hypothesis: "hello"), 1)
  }

  // MARK: - Finding pasted text the user typed on after

  func testBestPrefixStopsWhereThePastedTextEnds() {
    let pasted = TextScoring.tokens("Thanks, Preya. See you Thursday.")
    let field = TextScoring.tokens(
      "Thanks, Priya. See you Thursday. Also, can you send the deck?")

    XCTAssertEqual(TextScoring.bestPrefixLength(of: field, matching: pasted), 8)
  }

  func testBestPrefixCountsAChangedLastWordAsChangedNotDeleted() {
    let pasted = TextScoring.tokens("see you at three")
    let field = TextScoring.tokens("see you at four tomorrow morning")

    XCTAssertEqual(TextScoring.bestPrefixLength(of: field, matching: pasted), 4)
  }

  func testBestPrefixOfNothingIsNothing() {
    XCTAssertEqual(TextScoring.bestPrefixLength(of: [], matching: ["see", "you"]), 0)
    XCTAssertEqual(TextScoring.bestPrefixLength(of: ["see", "you"], matching: []), 0)
  }
}
