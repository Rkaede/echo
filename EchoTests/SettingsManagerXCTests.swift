import XCTest

@testable import Echo

final class SettingsManagerXCTests: XCTestCase {
  func testIdleTimeoutPresetsSpanThirtySecondsToThirtyMinutes() {
    XCTAssertEqual(SettingsManager.audioEngineIdleTimeoutPresets.first, 30)
    XCTAssertEqual(SettingsManager.audioEngineIdleTimeoutPresets.last, 1800)
    XCTAssertEqual(
      SettingsManager.audioEngineIdleTimeoutPresets,
      SettingsManager.audioEngineIdleTimeoutPresets.sorted()
    )
  }

  func testClampedIdleTimeoutBoundsOutOfRangeValues() {
    XCTAssertEqual(SettingsManager.clampedIdleTimeoutSeconds(10), 30)
    XCTAssertEqual(SettingsManager.clampedIdleTimeoutSeconds(30), 30)
    XCTAssertEqual(SettingsManager.clampedIdleTimeoutSeconds(240), 240)
    XCTAssertEqual(SettingsManager.clampedIdleTimeoutSeconds(1800), 1800)
    XCTAssertEqual(SettingsManager.clampedIdleTimeoutSeconds(7200), 1800)
  }

  func testIdleTimeoutPresetIndexSnapsToClosestStop() {
    XCTAssertEqual(SettingsManager.idleTimeoutPresetIndex(closestTo: 10), 0)
    XCTAssertEqual(SettingsManager.idleTimeoutPresetIndex(closestTo: 60), 1)
    XCTAssertEqual(SettingsManager.idleTimeoutPresetIndex(closestTo: 100), 2)
    XCTAssertEqual(SettingsManager.idleTimeoutPresetIndex(closestTo: 400), 4)
    XCTAssertEqual(SettingsManager.idleTimeoutPresetIndex(closestTo: 10_000), 8)
  }

  func testFormattedIdleTimeoutUsesSecondsBelowOneMinute() {
    XCTAssertEqual(SettingsManager.formattedIdleTimeout(seconds: 30), "30 sec")
    XCTAssertEqual(SettingsManager.formattedIdleTimeout(seconds: 60), "1 min")
    XCTAssertEqual(SettingsManager.formattedIdleTimeout(seconds: 90), "1 min 30 sec")
    XCTAssertEqual(SettingsManager.formattedIdleTimeout(seconds: 300), "5 min")
    XCTAssertEqual(SettingsManager.formattedIdleTimeout(seconds: 1800), "30 min")
  }

  // MARK: - History defaults

  func testUpdatingKeepsHistoryOffForSomeoneWhoNeverChoseIt() throws {
    let defaults = try makeDefaults()
    defaults.set(true, forKey: "hasCompletedOnboarding")

    SettingsManager.keepEarlierHistoryDefaults(in: defaults)

    XCTAssertEqual(defaults.object(forKey: "enableHistory") as? Bool, false)
    XCTAssertEqual(defaults.object(forKey: "saveAudioWithHistory") as? Bool, false)
  }

  func testUpdatingLeavesChoicesAlone() throws {
    let defaults = try makeDefaults()
    defaults.set(true, forKey: "hasCompletedOnboarding")
    defaults.set(true, forKey: "enableHistory")

    SettingsManager.keepEarlierHistoryDefaults(in: defaults)

    XCTAssertEqual(defaults.object(forKey: "enableHistory") as? Bool, true)
    // Recordings were never turned on, so they stay off.
    XCTAssertEqual(defaults.object(forKey: "saveAudioWithHistory") as? Bool, false)
  }

  func testNewInstallKeepsTheNewDefaultsAfterOnboarding() throws {
    let defaults = try makeDefaults()
    SettingsManager.keepEarlierHistoryDefaults(in: defaults)
    defaults.set(true, forKey: "hasCompletedOnboarding")

    // The next launch.
    SettingsManager.keepEarlierHistoryDefaults(in: defaults)

    XCTAssertNil(defaults.object(forKey: "enableHistory"))
    XCTAssertNil(defaults.object(forKey: "saveAudioWithHistory"))
  }

  private func makeDefaults() throws -> UserDefaults {
    let name = "SettingsManagerXCTests.\(UUID().uuidString)"
    addTeardownBlock { UserDefaults().removePersistentDomain(forName: name) }
    return try XCTUnwrap(UserDefaults(suiteName: name))
  }
}
