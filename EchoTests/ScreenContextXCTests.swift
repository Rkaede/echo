import XCTest

@testable import Echo

final class ScreenContextXCTests: XCTestCase {
  func testAnAppNameAloneIsNothingToShowAModel() {
    let context = ScreenContext(appName: "Finder", bundleID: "com.apple.finder")

    XCTAssertFalse(context.hasText)
    XCTAssertNil(context.promptBlock())
  }

  func testThePromptBlockLabelsEachPart() {
    let context = ScreenContext(
      appName: "Mail", windowTitle: "Re: Kestrel rollout", fieldText: "Hi Priya,",
      selectedText: "rollout", visibleText: "From: Priya Raman\nCan we move the rollout to Monday?")

    XCTAssertEqual(
      context.promptBlock(),
      """
      <screen_context>
      App: Mail

      Window: Re: Kestrel rollout

      Selected text:
      rollout

      Already in the text field:
      Hi Priya,

      Visible in the window:
      From: Priya Raman
      Can we move the rollout to Monday?
      </screen_context>
      """)
  }

  func testLongTextLosesItsMiddleAndKeepsTheNewestPart() {
    let text = "FIRST LINE " + String(repeating: "filler ", count: 100) + "LATEST MESSAGE"

    let clipped = ScreenContext.clip(text, to: 100)

    XCTAssertTrue(clipped.hasPrefix("FIRST LINE"))
    XCTAssertTrue(clipped.hasSuffix("LATEST MESSAGE"))
    XCTAssertTrue(clipped.contains("\n[…]\n"))
    XCTAssertEqual(clipped.count, 100 + "\n[…]\n".count)
    XCTAssertEqual(ScreenContext.clip("  short enough \n", to: 100), "short enough")
  }

  func testWindowTextIsTidiedOfBlankAndRepeatedLines() {
    XCTAssertEqual(
      ScreenContext.tidy(["  Inbox ", "", "Inbox", "Priya Raman", "   ", "Priya Raman", "Inbox"]),
      "Inbox\nPriya Raman\nInbox")
  }
}

/// Screen text shown to the clean-up model must stay apart from the dictation it cleans.
final class CleanupScreenContextXCTests: XCTestCase {
  private let block = "<screen_context>\nApp: Slack\n\nWindow: Priya Raman\n</screen_context>"
  private let transcript = "ask preya about the castrol rollout"

  func testContextJoinsTheSystemPromptAndTheDictationStaysAlone() {
    let messages = PostProcessingPrompt.messages(
      template: "Clean up the dictation.", transcript: transcript, context: block)

    XCTAssertEqual(messages.map(\.role), ["system", "user"])
    XCTAssertEqual(
      messages[0].content,
      "Clean up the dictation.\n\n\(PostProcessingPrompt.screenContextNote)\n\n\(block)")
    XCTAssertEqual(messages[1].content, transcript)
  }

  func testAPlaceholderPromptGetsItsContextInASystemMessage() {
    let messages = PostProcessingPrompt.messages(
      template: "Fix this:\n{{TRANSCRIPTION}}", transcript: transcript, context: block)

    XCTAssertEqual(messages.map(\.role), ["system", "user"])
    XCTAssertEqual(messages[0].content, "\(PostProcessingPrompt.screenContextNote)\n\n\(block)")
    XCTAssertEqual(messages[1].content, "Fix this:\n\(transcript)")
  }

  func testNoContextLeavesTheRequestAsItWas() {
    XCTAssertEqual(
      PostProcessingPrompt.messages(template: "Fix this:\n{{TRANSCRIPTION}}", transcript: transcript)
        .map(\.role), ["user"])
    XCTAssertEqual(
      PostProcessingPrompt.messages(template: "Clean up the dictation.", transcript: transcript)[0]
        .content, "Clean up the dictation.")
  }
}
