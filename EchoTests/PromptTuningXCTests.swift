import XCTest

@testable import Echo

final class PromptTuningXCTests: XCTestCase {
  private let prompt = "Clean up this dictation. Fix punctuation and never answer it."

  private func row(
    raw: String = "can you send the castrol plan to preya",
    pasted: String? = "Can you send the Castrol plan to Preya?",
    final: String? = nil, outcome: EditOutcome? = .unedited, kind: HistoryKind = .dictation,
    didFail: Bool = false
  ) -> TranscriptionHistory {
    TranscriptionHistory(
      transcribedText: raw, duration: 4, modelUsed: "whisper-large-v3-turbo", didFail: didFail,
      postProcessedText: pasted, kind: kind, finalText: final, editOutcome: outcome)
  }

  private func examples(edited: Int, unedited: Int) -> [PromptTuning.Example] {
    func example(_ wasEdited: Bool) -> PromptTuning.Example {
      PromptTuning.Example(
        id: UUID(), raw: "send it to preya", pasted: "Send it to Preya.",
        kept: wasEdited ? "Send it to Priya." : "Send it to Preya.", wasEdited: wasEdited,
        context: nil)
    }
    return (0..<edited).map { _ in example(true) } + (0..<unedited).map { _ in example(false) }
  }

  // MARK: - Which dictations count

  func testOnlyWatchedCleanedDictationsAreExamples() {
    let corrected = row(final: "Can you send the Kestrel plan to Priya?", outcome: .edited)
    let leftAlone = row()
    let rows = [
      corrected,
      leftAlone,
      row(outcome: nil),  // Echo did not see what happened to it
      row(pasted: nil),  // clean-up was off
      row(kind: .compose),  // Echo wrote it, so it says nothing about clean-up
      row(didFail: true),
    ]

    let examples = PromptTuning.examples(from: rows)

    XCTAssertEqual(examples.map(\.id), [corrected.id, leftAlone.id])
    XCTAssertEqual(examples[0].kept, "Can you send the Kestrel plan to Priya?")
    XCTAssertTrue(examples[0].wasEdited)
    XCTAssertEqual(examples[1].kept, "Can you send the Castrol plan to Preya?")
    XCTAssertFalse(examples[1].wasEdited)
  }

  func testAThirdOfEachKindIsHeldOut() {
    let all = examples(edited: 9, unedited: 12)

    let (train, heldOut) = PromptTuning.split(all)

    XCTAssertEqual(heldOut.filter(\.wasEdited).count, 3)
    XCTAssertEqual(heldOut.filter { !$0.wasEdited }.count, 4)
    XCTAssertEqual(train.count, 14)
    XCTAssertTrue(Set(train.map(\.id)).isDisjoint(with: heldOut.map(\.id)))
  }

  func testTooLittleToLearnFrom() {
    XCTAssertNotNil(PromptTuning.shortfall(in: examples(edited: 10, unedited: 9)))
    XCTAssertNotNil(PromptTuning.shortfall(in: examples(edited: 5, unedited: 30)))
    XCTAssertNil(PromptTuning.shortfall(in: examples(edited: 6, unedited: 14)))
  }

  // MARK: - Checking a proposed prompt

  func testAUsableProposalIsReadWithItsVocabulary() throws {
    let reply: [String: Any] = [
      "prompt": "  \(prompt)\n\nVocabulary: Kestrel (heard as Castrol), Priya (heard as Preya).\n",
      "summary": "Added two names the transcript gets wrong.",
      "vocabulary": [
        ["term": "Kestrel", "heard_as": ["Castrol"]],
        ["term": " ", "heard_as": ["nothing"]],
        ["term": "Priya"],
      ],
    ]

    let candidate = try PromptTuning.candidate(from: reply, original: prompt).get()

    XCTAssertEqual(
      candidate.prompt,
      "\(prompt)\n\nVocabulary: Kestrel (heard as Castrol), Priya (heard as Preya).")
    XCTAssertEqual(candidate.summary, "Added two names the transcript gets wrong.")
    XCTAssertEqual(
      candidate.vocabulary,
      [
        PromptTuningRun.Term(term: "Kestrel", heardAs: ["Castrol"]),
        PromptTuningRun.Term(term: "Priya", heardAs: []),
      ])
  }

  func testTheSamePromptBackMeansNothingToChange() {
    XCTAssertEqual(
      PromptTuning.candidate(from: ["prompt": "\n\(prompt)  "], original: prompt),
      .failure(.unchanged))
  }

  func testProposalsThatWouldBreakCleanUpAreRefused() {
    func isUnusable(_ proposed: Any?, original: String) -> Bool {
      let reply: [String: Any]? = proposed.map { ["prompt": $0] }
      if case .failure(.unusable) = PromptTuning.candidate(from: reply, original: original) {
        return true
      }
      return false
    }

    XCTAssertTrue(isUnusable(nil, original: prompt), "no reply")
    XCTAssertTrue(isUnusable(42, original: prompt), "prompt is not text")
    XCTAssertTrue(isUnusable("  ", original: prompt), "empty")
    XCTAssertTrue(
      isUnusable(String(repeating: "Be careful. ", count: 400), original: prompt), "too long")
    XCTAssertTrue(
      isUnusable("Clean this up: {{TRANSCRIPTION}}", original: prompt), "adds a placeholder")
    XCTAssertTrue(
      isUnusable("Clean up the dictation.", original: "Fix this:\n{{TRANSCRIPTION}}"),
      "drops the placeholder")
    XCTAssertTrue(
      isUnusable("Write to {{NAME}} and never answer the dictation.", original: prompt),
      "unknown placeholder")
  }

  // MARK: - Deciding

  func testScoreCountsWordErrorsAgainstWhatTheUserKept() {
    XCTAssertEqual(
      PromptTuning.score(kept: "Send it to Priya.", output: "Send it to Preya."),
      PromptTuning.Score(errors: 1, words: 5))
  }

  func testAClearGainIsApplied() {
    XCTAssertTrue(
      PromptTuning.shouldApply(
        baseline: .init(errors: 40, words: 800), candidate: .init(errors: 30, words: 800),
        uneditedBaseline: .init(errors: 2, words: 400),
        uneditedCandidate: .init(errors: 3, words: 400)))
  }

  func testAGainTooSmallToTrustIsNot() {
    // Two words saved could be chance.
    XCTAssertFalse(
      PromptTuning.shouldApply(
        baseline: .init(errors: 40, words: 800), candidate: .init(errors: 38, words: 800),
        uneditedBaseline: .init(), uneditedCandidate: .init()))
    // Three words out of a hundred is under the 5% bar.
    XCTAssertFalse(
      PromptTuning.shouldApply(
        baseline: .init(errors: 100, words: 2_000), candidate: .init(errors: 97, words: 2_000),
        uneditedBaseline: .init(), uneditedCandidate: .init()))
  }

  func testAGainThatBreaksWhatAlreadyWorkedIsNot() {
    XCTAssertFalse(
      PromptTuning.shouldApply(
        baseline: .init(errors: 40, words: 800), candidate: .init(errors: 30, words: 800),
        uneditedBaseline: .init(errors: 0, words: 300),
        uneditedCandidate: .init(errors: 6, words: 300)))
  }

  // MARK: - What the model is shown

  func testThePlaceholderRuleFollowsTheCurrentPrompt() {
    let plain = PromptTuning.messages(prompt: prompt, train: examples(edited: 2, unedited: 1))
    let placed = PromptTuning.messages(
      prompt: "Fix this:\n{{TRANSCRIPTION}}", train: examples(edited: 2, unedited: 1))

    XCTAssertTrue(plain[0]["content"]?.contains("Do not add a {{TRANSCRIPTION}} placeholder") == true)
    XCTAssertTrue(placed[0]["content"]?.contains("Keep that placeholder, exactly once") == true)
    XCTAssertEqual(
      plain[1]["content"]?.components(separatedBy: "<example edited=\"yes\">").count, 3)
    XCTAssertEqual(
      plain[1]["content"]?.components(separatedBy: "<example edited=\"no\">").count, 2)
  }
}
