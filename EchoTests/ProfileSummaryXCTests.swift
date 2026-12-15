import XCTest

@testable import Echo

final class ProfileSummaryXCTests: XCTestCase {
  private func profile(
    model: String = "whisper-large-v3-turbo", live: String = "", mode: ProfileMode = .dictate,
    cleanup: Bool = false, cleanupModel: String = "google/gemini-3.5-flash-lite",
    screen: Bool = false, tune: Bool = false, isDefault: Bool = false, enabled: Bool = true
  ) -> Profile {
    let created = Date(timeIntervalSince1970: 1_797_200_000)
    return Profile(
      id: "p1", title: "Coding", isDefault: isDefault, isEnabled: enabled, shortcut: "ctrl+alt+c",
      transcriptionModel: model, postProcessingEnabled: cleanup, postProcessingPrompt: "",
      postProcessingModel: cleanupModel, iconName: nil, iconColor: nil, createdAt: created,
      updatedAt: created, mode: mode, usesScreenContext: screen, autoTuneEnabled: tune,
      liveTranscription: live)
  }

  // MARK: - List line

  func testLineNamesTheTranscriptionModelThenTheCleanUp() {
    XCTAssertEqual(
      ProfileSummary.line(for: profile(model: "microsoft/mai-transcribe-2.5", cleanup: true)),
      "MAI-Transcribe-2.5 · Gemini 3.5 Flash-Lite")
    XCTAssertEqual(
      ProfileSummary.line(for: profile()), "Whisper Large V3 Turbo · no clean-up")
  }

  func testLineNamesTheLiveModelOverTheUploadFallback() {
    XCTAssertEqual(
      ProfileSummary.line(for: profile(live: "elevenlabs:scribe_v3_live", cleanup: true)),
      "Scribe v3 Live · Gemini 3.5 Flash-Lite")
    // ElevenLabs' tidying replaces clean-up for the live text.
    XCTAssertEqual(
      ProfileSummary.line(for: profile(live: "elevenlabs:scribe_v3_live:edit", cleanup: true)),
      "Scribe v3 Live · tidied by ElevenLabs")
  }

  func testComposeProfilesWriteWhateverTheirCleanUpSetting() {
    XCTAssertEqual(
      ProfileSummary.line(for: profile(mode: .compose, cleanup: true)),
      "Whisper Large V3 Turbo · writes for you")
  }

  func testModelsEchoNoLongerOffersStillGetALine() {
    // An unknown transcription model shows its ID; an unknown clean-up model runs on the
    // default, so the line names the default.
    XCTAssertEqual(
      ProfileSummary.line(
        for: profile(model: "distil-whisper-large-v3-en", cleanup: true, cleanupModel: "llama-3")),
      "distil-whisper-large-v3-en · \(PostProcessingModelOption.recommendedOption!.label)")
  }

  // MARK: - Advanced fold

  func testAdvancedListsOnlyWhatTheFoldShows() {
    XCTAssertEqual(
      ProfileSummary.advancedItems(
        for: profile(cleanup: true, screen: true, tune: true), isNewDraft: false),
      ["reads the screen", "learning"])
    // Both depend on clean-up, and learning on a saved profile.
    XCTAssertEqual(
      ProfileSummary.advancedItems(for: profile(screen: true, tune: true), isNewDraft: false), [])
    XCTAssertEqual(
      ProfileSummary.advancedItems(
        for: profile(mode: .compose, cleanup: true, screen: true), isNewDraft: false), [])
    XCTAssertEqual(
      ProfileSummary.advancedItems(
        for: profile(cleanup: true, screen: true, tune: true), isNewDraft: true),
      ["reads the screen"])
  }

  func testAdvancedNamesTidyingDefaultAndDisabled() {
    XCTAssertEqual(
      ProfileSummary.advancedItems(
        for: profile(live: "elevenlabs:scribe_v2_realtime:edit", isDefault: true),
        isNewDraft: false),
      ["ElevenLabs tidy", "default"])
    XCTAssertEqual(
      ProfileSummary.advancedItems(for: profile(enabled: false), isNewDraft: false), ["disabled"])
  }
}
