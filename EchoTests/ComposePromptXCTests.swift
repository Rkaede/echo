import XCTest

@testable import Echo

final class ComposePromptXCTests: XCTestCase {
  private let thread = ScreenContext(
    appName: "Slack", bundleID: "com.tinyspeck.slackmacgap", windowTitle: "Priya Raman",
    visibleText: "Priya Raman: Does Thursday at 2 still work for the review?")

  // MARK: - Making a reply ready to paste

  func testWrappingQuotesAndCodeFencesAreRemoved() {
    XCTAssertEqual(ComposePrompt.cleaned("\"Thursday works for me.\"\n"), "Thursday works for me.")
    XCTAssertEqual(ComposePrompt.cleaned("“Thursday works for me.”"), "Thursday works for me.")
    XCTAssertEqual(ComposePrompt.cleaned("```\nThursday works.\n```"), "Thursday works.")
    XCTAssertEqual(ComposePrompt.cleaned("```text\nThursday works.\n```"), "Thursday works.")
  }

  func testQuotationsInsideTheTextAreKept() {
    let reply = "\"Thursday\" works, but you said \"morning\""
    XCTAssertEqual(ComposePrompt.cleaned(reply), reply)
  }

  func testNothingToWriteIsNil() {
    XCTAssertNil(ComposePrompt.cleaned("NOTHING"))
    XCTAssertNil(ComposePrompt.cleaned(" nothing\n"))
    XCTAssertNil(ComposePrompt.cleaned("  "))
    XCTAssertEqual(ComposePrompt.cleaned("Nothing to add from my side."), "Nothing to add from my side.")
  }

  // MARK: - What the model is sent

  func testTheSystemMessageOnlyGrowsWithWhatIsKnown() {
    XCTAssertEqual(
      ComposePrompt.systemMessage(style: nil, examples: [], extraInstructions: "  "),
      ComposePrompt.rules)

    let full = ComposePrompt.systemMessage(
      style: "Short sentences. British spelling.", examples: ["On it, back to you by 4."],
      extraInstructions: "Sign off with Corey.")

    XCTAssertTrue(full.hasPrefix(ComposePrompt.rules))
    XCTAssertTrue(full.contains("<writing_style>\nShort sentences. British spelling.\n</writing_style>"))
    XCTAssertTrue(full.contains("<example>\nOn it, back to you by 4.\n</example>"))
    XCTAssertTrue(full.contains("<user_instructions>\nSign off with Corey.\n</user_instructions>"))
  }

  func testTheInstructionFollowsWhatIsOnScreen() throws {
    let message = ComposePrompt.instructionMessage(
      " tell her Thursday works but push it to three ", context: thread)

    let screen = try XCTUnwrap(message.range(of: "<screen_context>"))
    let instruction = try XCTUnwrap(
      message.range(
        of: "<instruction>\ntell her Thursday works but push it to three\n</instruction>"))
    XCTAssertLessThan(screen.lowerBound, instruction.lowerBound)
    XCTAssertTrue(message.contains("Priya Raman: Does Thursday at 2 still work"))
  }

  func testAnInstructionWithNothingOnScreenStandsAlone() {
    let message = ComposePrompt.instructionMessage("say I am running late", context: nil)

    XCTAssertFalse(message.contains("<screen_context>"))
    XCTAssertTrue(message.hasPrefix("<instruction>\nsay I am running late\n</instruction>"))
  }
}

final class ProfileRouterXCTests: XCTestCase {
  private func profile(
    _ title: String, hint: String, isEnabled: Bool = true, model: String = "whisper-large-v3-turbo"
  ) -> Profile {
    Profile(
      id: title.lowercased(), title: title, isDefault: false, isEnabled: isEnabled, shortcut: nil,
      transcriptionModel: model, postProcessingEnabled: true, postProcessingPrompt: "",
      postProcessingModel: "openai/gpt-oss-20b", iconName: nil, iconColor: nil,
      createdAt: Date(), updatedAt: Date(), routingHint: hint)
  }

  func testOnlyProfilesEchoCouldSwitchToAreCandidates() {
    let profiles = [
      profile("Chat", hint: " Slack and Messages, short casual replies "),
      profile("Email", hint: "Mail and Gmail"),
      profile("Code", hint: ""),
      profile("Legal", hint: "Contracts", isEnabled: false),
      profile("Notes", hint: "Obsidian", model: "microsoft/mai-transcribe-2"),
    ]

    let candidates = ProfileRouter.candidates(from: profiles) {
      $0.transcriptionModel == "whisper-large-v3-turbo"
    }

    XCTAssertEqual(
      candidates,
      [
        .init(id: "chat", title: "Chat", hint: "Slack and Messages, short casual replies"),
        .init(id: "email", title: "Email", hint: "Mail and Gmail"),
      ])
  }

  func testTheReplyNamesACandidateByNumber() {
    let candidates = [
      ProfileRouter.Candidate(id: "chat", title: "Chat", hint: "Slack"),
      ProfileRouter.Candidate(id: "email", title: "Email", hint: "Mail"),
    ]

    XCTAssertEqual(ProfileRouter.choice(from: "2", among: candidates)?.id, "email")
    XCTAssertEqual(ProfileRouter.choice(from: "Profile 1.", among: candidates)?.id, "chat")
    XCTAssertNil(ProfileRouter.choice(from: "0", among: candidates))
    XCTAssertNil(ProfileRouter.choice(from: "7", among: candidates))
    XCTAssertNil(ProfileRouter.choice(from: "None of them fit.", among: candidates))
  }

  func testTheModelSeesTheAppTheWindowAndANumberedList() {
    let context = ScreenContext(
      appName: "Slack", windowTitle: "Priya Raman",
      visibleText: String(repeating: "older message ", count: 200) + "LATEST MESSAGE")
    let messages = ProfileRouter.messages(
      candidates: [
        .init(id: "chat", title: "Chat", hint: "Slack"),
        .init(id: "email", title: "Email", hint: "Mail"),
      ], context: context)

    XCTAssertEqual(messages.map(\.role), ["system", "user"])
    let user = messages[1].content
    XCTAssertTrue(user.hasPrefix("App: Slack\n\nWindow: Priya Raman\n\nOn screen:\n"))
    XCTAssertTrue(user.hasSuffix("Profiles:\n1. Chat: Slack\n2. Email: Mail"))
    // The window's text is cut down, keeping the newest part.
    XCTAssertTrue(user.contains("LATEST MESSAGE"))
    XCTAssertLessThan(user.count, 800)
  }
}
