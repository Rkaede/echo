import XCTest

@testable import Echo

/// The saved profile can change while the editor holds changes of its own: prompt tuning writes
/// a new prompt, and the list can make another profile the default.
final class ProfileEditingXCTests: XCTestCase {
  private let saved = Profile(
    id: "p1", title: "Coding", isDefault: true, isEnabled: true, shortcut: "ctrl+alt+c",
    transcriptionModel: "whisper-large-v3-turbo", postProcessingEnabled: true,
    postProcessingPrompt: "Fix punctuation.", postProcessingModel: "openai/gpt-oss-20b",
    iconName: nil, iconColor: nil, createdAt: Date(timeIntervalSince1970: 1_797_200_000),
    updatedAt: Date(timeIntervalSince1970: 1_797_200_000))

  /// What tuning leaves behind, after another profile was made the default.
  private var latest: Profile {
    var latest = saved
    latest.postProcessingPrompt = "Fix punctuation. Spell it Xcode."
    latest.isDefault = false
    latest.updatedAt = Date(timeIntervalSince1970: 1_797_290_000)
    return latest
  }

  func testWithoutChangesTheEditorShowsTheNewerVersion() {
    XCTAssertEqual(ProfileEditing.merge(saved, changedFrom: saved, onto: latest), latest)
  }

  func testATypedNameKeepsTheTunedPrompt() {
    var edited = saved
    edited.title = "Code"
    let merged = ProfileEditing.merge(edited, changedFrom: saved, onto: latest)
    XCTAssertEqual(merged.title, "Code")
    XCTAssertEqual(merged.postProcessingPrompt, "Fix punctuation. Spell it Xcode.")
    XCTAssertFalse(merged.isDefault)
  }

  func testATypedPromptWinsOverTheTunedOne() {
    var edited = saved
    edited.postProcessingPrompt = "Fix punctuation and casing."
    let merged = ProfileEditing.merge(edited, changedFrom: saved, onto: latest)
    XCTAssertEqual(merged.postProcessingPrompt, "Fix punctuation and casing.")
  }

  /// After a save the merged version has to equal the saved one, or it would be written again.
  func testASavedChangeIsNoLongerAChange() {
    var edited = saved
    edited.title = "Code"
    var written = edited
    written.updatedAt = Date(timeIntervalSince1970: 1_797_290_000)
    XCTAssertEqual(ProfileEditing.merge(edited, changedFrom: saved, onto: written), written)
  }
}
