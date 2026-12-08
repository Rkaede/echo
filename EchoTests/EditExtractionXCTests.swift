import XCTest

@testable import Echo

final class EditExtractionXCTests: XCTestCase {
  // MARK: - A correction in a chat field

  func testACorrectedNameInAnOtherwiseEmptyField() throws {
    let pasted = "Thanks Preya, Thursday at 3 works for me."
    let anchor = try XCTUnwrap(
      EditExtraction.anchor(pasted: pasted, in: pasted, cursor: (pasted as NSString).length))
    let later = "Thanks Priya, Thursday at 3 works for me."

    let current = try XCTUnwrap(
      EditExtraction.currentText(pasted: pasted, anchor: anchor, in: later))
    let result = try XCTUnwrap(EditExtraction.outcome(pasted: pasted, current: current))

    XCTAssertEqual(result.outcome, .edited)
    XCTAssertEqual(result.finalText, later)
  }

  func testASentMessageLeavesNothingToLearnFrom() throws {
    let pasted = "Thanks Priya, Thursday at 3 works for me."
    let anchor = try XCTUnwrap(EditExtraction.anchor(pasted: pasted, in: pasted))

    // The field empties when the message is sent.
    let current = try XCTUnwrap(EditExtraction.currentText(pasted: pasted, anchor: anchor, in: ""))

    XCTAssertNil(EditExtraction.outcome(pasted: pasted, current: current))
  }

  // MARK: - A paste inside a document

  private let before = "Notes from the planning call on Tuesday afternoon with the platform team.\n"
  private let after = "\nNext steps are tracked in Linear and will be reviewed on Friday morning."

  func testOnlyThePastedTextIsFollowedWhenTheDocumentChangesAroundIt() throws {
    let pasted = "We agreed to ship the Castrol migration in two phases."
    let anchor = try XCTUnwrap(
      EditExtraction.anchor(pasted: pasted, in: before + pasted + after))
    // The user fixes the name, and adds a title above and a line below.
    let later =
      "Planning call\n" + before + "We agreed to ship the Kestrel migration in two phases."
      + after + "\nOwner: Dana."

    XCTAssertEqual(
      EditExtraction.currentText(pasted: pasted, anchor: anchor, in: later),
      "We agreed to ship the Kestrel migration in two phases.")
  }

  func testAnchorsHoldNoMoreThanTheTextNextToThePaste() throws {
    let pasted = "We agreed to ship the Kestrel migration in two phases."
    let anchor = try XCTUnwrap(
      EditExtraction.anchor(pasted: pasted, in: before + pasted + after))

    XCTAssertEqual(anchor.before, String(before.suffix(EditExtraction.anchorLength)))
    XCTAssertEqual(anchor.after, String(after.prefix(EditExtraction.anchorLength)))
  }

  func testTextThePastedTextIsNoLongerInCannotBeFollowed() throws {
    let pasted = "We agreed to ship the Kestrel migration in two phases."
    let anchor = try XCTUnwrap(
      EditExtraction.anchor(pasted: pasted, in: before + pasted + after))

    XCTAssertNil(
      EditExtraction.currentText(
        pasted: pasted, anchor: anchor, in: "A different document altogether."))
  }

  // MARK: - Typing on after the paste

  func testWordsTypedAfterThePasteAreNotPartOfIt() throws {
    let greeting = "Hi Sam,\n\n"
    let pasted = "The invoice went out this morning."
    let anchor = try XCTUnwrap(EditExtraction.anchor(pasted: pasted, in: greeting + pasted))
    let later = greeting + pasted + " Let me know if it has not arrived by Friday."

    let current = try XCTUnwrap(
      EditExtraction.currentText(pasted: pasted, anchor: anchor, in: later))

    XCTAssertEqual(current, pasted)
    XCTAssertEqual(EditExtraction.outcome(pasted: pasted, current: current)?.outcome, .unedited)
  }

  // MARK: - Which copy

  func testTheCopyAtTheCursorIsTheOnePasted() {
    let field = "Sounds good. Sounds good."

    XCTAssertEqual(
      EditExtraction.anchor(pasted: "Sounds good.", in: field, cursor: 12),
      EditExtraction.Anchor(before: "", after: " Sounds good."))
    XCTAssertEqual(
      EditExtraction.anchor(pasted: "Sounds good.", in: field),
      EditExtraction.Anchor(before: "Sounds good. ", after: ""))
  }

  func testTextThatIsNotInTheFieldHasNoAnchor() {
    XCTAssertNil(EditExtraction.anchor(pasted: "Sounds good.", in: "Something else"))
    XCTAssertNil(EditExtraction.anchor(pasted: "", in: "Something else"))
  }

  // MARK: - Outcome

  func testReflowedTextIsUnedited() {
    let result = EditExtraction.outcome(
      pasted: "Line one.\nLine two.", current: "Line one. Line two.  ")

    XCTAssertEqual(result?.outcome, .unedited)
    XCTAssertNil(result?.finalText)
  }

  func testAReplacementIsNotACorrection() {
    XCTAssertNil(
      EditExtraction.outcome(
        pasted: "Sounds good, see you then.",
        current: "Actually I can't make it, can we do next week instead?"))
  }
}
