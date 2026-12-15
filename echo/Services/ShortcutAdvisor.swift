import Carbon.HIToolbox
import CoreGraphics
import Foundation

/// Something in Echo that a shortcut already starts.
struct ShortcutUse {
  /// As it reads after "already used by".
  let name: String
  let shortcut: String?

  /// Every shortcut Echo has now, apart from the one belonging to the profile being edited.
  @MainActor
  static func current(excludingProfile id: String) -> [ShortcutUse] {
    let settings = SettingsManager.shared
    return ProfilesService.shared.profiles.filter { $0.id != id }
      .map { ShortcutUse(name: "“\($0.title)”", shortcut: $0.shortcut) } + [
        ShortcutUse(name: "Notes mode", shortcut: settings.notesModeShortcut),
        ShortcutUse(name: "Previous profile", shortcut: settings.previousProfileShortcut),
        ShortcutUse(name: "Next profile", shortcut: settings.nextProfileShortcut),
        ShortcutUse(name: "Draft replies", shortcut: settings.activeDraftShortcut),
      ]
  }
}

/// Why a shortcut is a poor choice.
enum ShortcutProblem: Equatable {
  case unsupported
  case reserved
  case usedBy(String)
  /// macOS has it too. Which of the two gets the key press depends on the shortcut, so it is
  /// allowed with a warning.
  case usedByMacOS

  var isBlocking: Bool { self != .usedByMacOS }

  func message(for shortcut: String) -> String {
    let keys = ShortcutRecorderView.displayText(for: shortcut)
    switch self {
    case .unsupported: return "\(keys) can't be used. Try another."
    case .reserved: return "\(keys) is reserved. Try another."
    case .usedBy(let name): return "\(keys) is already used by \(name)"
    case .usedByMacOS: return "macOS also uses \(keys), so it may not reach Echo"
    }
  }
}

/// Suggests shortcuts and finds conflicts. It knows Echo's own shortcuts and the ones turned on
/// in System Settings. macOS does not say which shortcuts other apps have registered.
enum ShortcutAdvisor {
  static func problem(
    with shortcut: String, uses: [ShortcutUse], system: [ShortcutUtils.ParsedShortcut]
  ) -> ShortcutProblem? {
    let normalized = ShortcutUtils.normalize(shortcut)
    if ShortcutUtils.reserved.contains(normalized) { return .reserved }
    guard let parsed = ShortcutUtils.parse(normalized) else { return .unsupported }
    let use = uses.first { use in
      use.shortcut.flatMap(ShortcutUtils.parse)?.hasSameKeys(as: parsed) == true
    }
    if let use { return .usedBy(use.name) }
    return system.contains { $0.hasSameKeys(as: parsed) } ? .usedByMacOS : nil
  }

  /// Free shortcuts for a profile: ⌃⌥, as Echo's own shortcuts use, with the first letters of
  /// the words in its name, then the name's other letters, then a number.
  static func suggestions(
    for title: String, uses: [ShortcutUse], system: [ShortcutUtils.ParsedShortcut],
    limit: Int = 3
  ) -> [String] {
    let plain = title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    let words = plain.split { !$0.isLetter && !$0.isNumber }
    let keys = words.compactMap(\.first) + words.joined() + "123456789"

    var suggestions: [String] = []
    for key in keys where KeyCodeMapping.characterKeys[String(key)] != nil {
      let shortcut = "ctrl+alt+\(key)"
      guard !suggestions.contains(shortcut),
        problem(with: shortcut, uses: uses, system: system) == nil
      else { continue }
      suggestions.append(shortcut)
      if suggestions.count == limit { break }
    }
    return suggestions
  }

  // MARK: - macOS shortcuts

  /// The shortcuts turned on in System Settings › Keyboard.
  static func systemShortcuts() -> [ShortcutUtils.ParsedShortcut] {
    var result: Unmanaged<CFArray>?
    guard CopySymbolicHotKeys(&result) == noErr,
      let entries = result?.takeRetainedValue() as? [[String: Any]]
    else { return [] }
    return systemShortcuts(from: entries)
  }

  static func systemShortcuts(from entries: [[String: Any]]) -> [ShortcutUtils.ParsedShortcut] {
    entries.compactMap { entry in
      guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
        let keyCode = entry[kHISymbolicHotKeyCode as String] as? Int,
        let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int,
        // Stands for "no key".
        keyCode != 0xFFFF
      else { return nil }

      // Function and arrow keys always carry the fn flag. On any other key it means fn is held,
      // which Echo's shortcuts cannot ask for.
      let hasFn = modifiers & Int(kEventKeyModifierFnMask) != 0
      guard !hasFn || KeyCodeMapping.specialKeys.values.contains(Int64(keyCode)) else { return nil }

      var flags = CGEventFlags()
      if modifiers & cmdKey != 0 { flags.insert(.maskCommand) }
      if modifiers & shiftKey != 0 { flags.insert(.maskShift) }
      if modifiers & optionKey != 0 { flags.insert(.maskAlternate) }
      if modifiers & controlKey != 0 { flags.insert(.maskControl) }
      return ShortcutUtils.ParsedShortcut(keyCode: Int64(keyCode), modifiers: flags, key: "")
    }
  }
}
