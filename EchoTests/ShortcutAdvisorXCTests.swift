import Carbon.HIToolbox
import XCTest

@testable import Echo

final class ShortcutAdvisorXCTests: XCTestCase {
  private let uses = [
    ShortcutUse(name: "Notes mode", shortcut: "ctrl+alt+n"),
    ShortcutUse(name: "“Coding”", shortcut: "ctrl+alt+c"),
    ShortcutUse(name: "Draft replies", shortcut: nil),
  ]

  /// An entry as macOS lists it.
  private func entry(_ keyCode: Int, _ modifiers: Int, enabled: Bool = true) -> [String: Any] {
    [
      kHISymbolicHotKeyCode as String: keyCode,
      kHISymbolicHotKeyModifiers as String: modifiers,
      kHISymbolicHotKeyEnabled as String: enabled,
    ]
  }

  // MARK: - Suggestions

  func testSuggestionsStartWithTheFirstLetterOfEachWord() {
    XCTAssertEqual(
      ShortcutAdvisor.suggestions(for: "Write for me", uses: uses, system: []),
      ["ctrl+alt+w", "ctrl+alt+f", "ctrl+alt+m"])
  }

  func testSuggestionsSkipShortcutsEchoOrMacOSHas() {
    let system = ShortcutAdvisor.systemShortcuts(from: [
      entry(kVK_ANSI_O, controlKey | optionKey)
    ])
    XCTAssertEqual(
      ShortcutAdvisor.suggestions(for: "Casual Notes", uses: uses, system: system),
      ["ctrl+alt+a", "ctrl+alt+s", "ctrl+alt+u"])
  }

  func testNamesWithoutUsableLettersGetNumbers() {
    XCTAssertEqual(
      ShortcutAdvisor.suggestions(for: "日本語", uses: uses, system: []),
      ["ctrl+alt+1", "ctrl+alt+2", "ctrl+alt+3"])
    XCTAssertEqual(
      ShortcutAdvisor.suggestions(for: "Émails", uses: uses, system: [], limit: 1), ["ctrl+alt+e"])
  }

  // MARK: - Conflicts

  func testAShortcutEchoHasIsBlockedAndNamesItsOwner() {
    // Recorded with its modifiers in another order.
    let problem = ShortcutAdvisor.problem(with: "alt+ctrl+N", uses: uses, system: [])
    XCTAssertEqual(problem, .usedBy("Notes mode"))
    XCTAssertEqual(problem?.isBlocking, true)
    XCTAssertNil(ShortcutAdvisor.problem(with: "ctrl+alt+shift+n", uses: uses, system: []))
  }

  func testAMacOSShortcutIsAllowedWithAWarning() {
    let system = ShortcutAdvisor.systemShortcuts(from: [entry(kVK_Space, cmdKey)])
    let problem = ShortcutAdvisor.problem(with: "cmd+space", uses: uses, system: system)
    XCTAssertEqual(problem, .usedByMacOS)
    XCTAssertEqual(problem?.isBlocking, false)
  }

  func testReservedAndUnsupportedShortcutsAreBlocked() {
    XCTAssertEqual(ShortcutAdvisor.problem(with: "cmd+q", uses: [], system: []), .reserved)
    XCTAssertEqual(ShortcutAdvisor.problem(with: "ctrl+é", uses: [], system: []), .unsupported)
  }

  // MARK: - Reading the macOS list

  func testOnlyShortcutsThatCanMatchAreRead() {
    let fn = Int(kEventKeyModifierFnMask)
    let system = ShortcutAdvisor.systemShortcuts(from: [
      entry(kVK_UpArrow, controlKey | fn),  // Mission Control: arrows always carry fn
      entry(kVK_ANSI_Q, fn),  // Quick Note: fn is really held
      entry(kVK_ANSI_3, cmdKey | shiftKey, enabled: false),
      entry(0xFFFF, 0),  // no key assigned
    ])
    XCTAssertEqual(system.count, 1)
    XCTAssertEqual(
      ShortcutAdvisor.problem(with: "ctrl+up", uses: [], system: system), .usedByMacOS)
    XCTAssertNil(ShortcutAdvisor.problem(with: "q", uses: [], system: system))
  }
}
