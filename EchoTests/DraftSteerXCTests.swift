import XCTest

@testable import Echo

final class DraftSteerXCTests: XCTestCase {
  func testABareYesPastesTheDraft() {
    for spoken in ["Yes.", "Sounds good!", "That's fine", "OK", "  send it ", "Insert it"] {
      XCTAssertEqual(DraftSteer.interpret(spoken), .accept, spoken)
    }
  }

  func testABareNoDropsTheDraft() {
    for spoken in ["No", "Never mind.", "Don't send it", "Scrap that"] {
      XCTAssertEqual(DraftSteer.interpret(spoken), .dismiss, spoken)
    }
  }

  func testAnythingElseIsAChangeToMake() {
    XCTAssertEqual(DraftSteer.interpret("Warmer"), .revise("Warmer"))
    XCTAssertEqual(DraftSteer.interpret(" make it shorter "), .revise("make it shorter"))
    // A no with more after it is an instruction, not a dismissal.
    XCTAssertEqual(
      DraftSteer.interpret("No, decline politely."), .revise("No, decline politely."))
    XCTAssertEqual(
      DraftSteer.interpret("Yes but say Friday instead"), .revise("Yes but say Friday instead"))
  }
}
