import Foundation
import SwiftUI
import CoreGraphics

/// What a profile does with the words it hears.
enum ProfileMode: String, Codable, CaseIterable, Identifiable {
    /// Pastes what was said, cleaned up when post-processing is on.
    case dictate
    /// Treats what was said as an instruction and writes the text it asks for, using what is
    /// on screen and the user's writing style ("tell her Thursday works").
    case compose

    var id: String { rawValue }

    var label: String {
        switch self {
        case .dictate: return "Dictate"
        case .compose: return "Write for me"
        }
    }

    /// Shown under the mode picker. Both fit on one line, so switching mode moves nothing.
    var explanation: String {
        switch self {
        case .dictate: return "Pastes what you say"
        case .compose: return "Say “tell her Thursday works” and Echo writes the message"
        }
    }
}

struct Profile: Identifiable, Codable, Equatable {
    let id: String
    var title: String
    var isDefault: Bool
    var isEnabled: Bool
    var shortcut: String?
    var transcriptionModel: String
    var postProcessingEnabled: Bool
    var postProcessingPrompt: String
    var postProcessingModel: String
    var iconName: String?
    var iconColor: String?
    let createdAt: Date
    var updatedAt: Date
    // Added in schema v10. They have defaults so profiles made before it need no changes.
    var mode: ProfileMode = .dictate
    /// Dictate mode: show the clean-up model what is on screen, so names are spelt as they
    /// appear there. Compose mode always reads the screen.
    var usesScreenContext: Bool = false
    /// When to use this profile, in the user's words. Read when Echo picks the profile from
    /// what is on screen.
    var routingHint: String = ""
    /// Let Echo rewrite the clean-up prompt from the user's corrections (`PromptTuner`).
    var autoTuneEnabled: Bool = false
    /// Compose mode: what the writer should keep to for this profile ("British English, sign
    /// off with my first name"). Kept apart from the clean-up prompt, which says the opposite
    /// of what a writer needs: never to answer or act on what was said.
    var composeInstructions: String = ""
    /// Added in schema v11. Off (empty) by default. When set (`LiveTranscriptionConfig`), audio
    /// is streamed for transcription while the user speaks, and the recording is uploaded as
    /// usual if the stream fails.
    var liveTranscription: String = ""
    /// Added in schema v12. Compose mode: the model that writes (`AssistantModelOption.value`),
    /// or empty to follow the one in Settings › Assistant.
    var writingModel: String = ""

    var liveTranscriptionConfig: LiveTranscriptionConfig? {
        LiveTranscriptionConfig(storageValue: liveTranscription)
    }
}

struct AppAssignment: Identifiable, Codable, Equatable {
    var id: String { bundleId }
    let bundleId: String
    let appName: String
    let profileId: String
    let createdAt: Date
}

enum ProfileValidationError: LocalizedError, Equatable {
    case invalidTitle
    case duplicateTitle
    case reservedShortcut
    case duplicateShortcut
    case invalidShortcut
    case invalidModel
    case invalidPostProcessingModel
    case invalidIcon
    case invalidColor
    case invalidPromptPlaceholders
    case defaultMustBeEnabled

    var errorDescription: String? {
        switch self {
        case .invalidTitle: return "Title must be 1–64 characters."
        case .duplicateTitle: return "Another profile already uses this title."
        case .reservedShortcut: return "This shortcut is reserved."
        case .duplicateShortcut: return "Another action or profile already uses this shortcut."
        case .invalidShortcut: return "This shortcut is not supported. Choose another key combination."
        case .invalidModel: return "Selected model is not supported."
        case .invalidPostProcessingModel: return "Selected post-processing model is not supported."
        case .invalidIcon: return "Invalid icon name."
        case .invalidColor: return "Invalid color value."
        case .invalidPromptPlaceholders: return "Unknown placeholders in prompt. Only {{TRANSCRIPTION}} supported."
        case .defaultMustBeEnabled: return "Default profile must remain enabled."
        }
    }
}

enum ShortcutUtils {
    static let reserved: Set<String> = [
        "cmd+q", "cmd+w", "cmd+h", "cmd+m", "fn", "esc", "escape"
    ]

    static func validate(_ shortcut: String?, against others: [String?]) throws {
        guard let shortcut, !shortcut.isEmpty else { return }
        let normalized = normalize(shortcut)
        if reserved.contains(normalized) { throw ProfileValidationError.reservedShortcut }
        guard let parsed = parse(normalized) else { throw ProfileValidationError.invalidShortcut }
        if others.compactMap({ $0.flatMap(parse) }).contains(where: {
            $0.hasSameKeys(as: parsed)
        }) {
            throw ProfileValidationError.duplicateShortcut
        }
    }

    static func normalize(_ raw: String) -> String {
        let parts = raw.lowercased()
            .replacingOccurrences(of: " ", with: "")
            .split(separator: "+")
        var mods: [String] = []
        var key: String = ""
        for p in parts {
            switch p {
            case "cmd", "ctrl", "control", "alt", "option", "shift":
                let norm = (p == "control" ? "ctrl" : (p == "option" ? "alt" : String(p)))
                mods.append(norm)
            default:
                key = String(p)
            }
        }
        let orderedMods = ["ctrl", "alt", "shift", "cmd"].filter { mods.contains($0) }
        return (orderedMods + (key.isEmpty ? [] : [key])).joined(separator: "+")
    }

    struct ParsedShortcut {
        let keyCode: Int64
        let modifiers: CGEventFlags
        let key: String

        func hasSameKeys(as other: ParsedShortcut) -> Bool {
            keyCode == other.keyCode && modifiers == other.modifiers
        }
    }

    static func parse(_ shortcut: String) -> ParsedShortcut? {
        let normalized = normalize(shortcut)
        let parts = normalized.split(separator: "+").map { String($0) }

        guard !parts.isEmpty else { return nil }

        var modifiers = CGEventFlags()
        var keyString = ""

        for part in parts {
            switch part {
            case "cmd":
                modifiers.insert(.maskCommand)
            case "ctrl":
                modifiers.insert(.maskControl)
            case "alt":
                modifiers.insert(.maskAlternate)
            case "shift":
                modifiers.insert(.maskShift)
            default:
                keyString = part
            }
        }

        guard !keyString.isEmpty, let keyCode = keyCodeForString(keyString) else { return nil }

        return ParsedShortcut(keyCode: keyCode, modifiers: modifiers, key: keyString)
    }

    private static func keyCodeForString(_ key: String) -> Int64? {
        return KeyCodeMapping.keyCode(for: key)
    }
}

enum ProfileValidator {
    static func validatePrompt(_ prompt: String) -> Bool {
        // Allow empty; if enabled and empty, service can warn later.
        guard !prompt.isEmpty else { return true }
        // Only allow {{TRANSCRIPTION}} placeholder if any braces are present
        let pattern = #"\{\{([A-Z_]+)\}\}"#
        if let regex = try? NSRegularExpression(pattern: pattern) {
            let matches = regex.matches(in: prompt, range: NSRange(prompt.startIndex..., in: prompt))
            for m in matches {
                if let r = Range(m.range(at: 1), in: prompt) {
                    if prompt[r] != "TRANSCRIPTION" { return false }
                }
            }
        }
        return true
    }
}
