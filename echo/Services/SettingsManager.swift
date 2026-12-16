import Foundation
import SwiftUI

enum AudioEngineIdlePolicy: String, CaseIterable {
  case stopWhenIdle
  case idleTimeout
  case alwaysOn
}

@MainActor
class SettingsManager: ObservableObject {
  static let shared = SettingsManager()
  
  private let keychainManager = KeychainManager.shared
  private var hasLoadedAPIKey = false
  private var hasMigrated = false
  private var cachedAPIKey: String = ""
  private var hasLoadedOpenRouterKey = false
  private var cachedOpenRouterKey: String = ""
  private var hasLoadedAnthropicKey = false
  private var cachedAnthropicKey: String = ""

  // All settings using @AppStorage for consistent storage
  @AppStorage("autoStart") var autoStart = false
  @AppStorage("showInDock") var showInDock = false
  @AppStorage("audioQuality") var audioQuality = "High"
  @AppStorage("autoTranscribe") var autoTranscribe = true
  @AppStorage("selectedModel") var selectedModel = Constants.API.whisperModel
  @AppStorage("hasCompletedOnboarding") var hasCompletedOnboarding = false
  @AppStorage("restoreClipboard") var restoreClipboard = true
  /// On for new installs. Anyone who used Echo while these were off keeps them off
  /// (`keepEarlierHistoryDefaults`).
  @AppStorage("enableHistory") var enableHistory = true
  @AppStorage("saveAudioWithHistory") var saveAudioWithHistory = true
  @AppStorage("audioStoragePath") var audioStoragePath = ""
  @AppStorage("audioStorageBookmark") var audioStorageBookmark = Data()
  @AppStorage("soundEnabled") var soundEnabled = true
  @AppStorage("soundOnRecordingStart") var soundOnRecordingStart = true
  @AppStorage("soundOnTranscriptionComplete") var soundOnTranscriptionComplete = true
  @AppStorage("recordingStartSound") var recordingStartSound = SoundOption.defaultRecordingStart.id
  @AppStorage("transcriptionCompleteSound") var transcriptionCompleteSound =
    SoundOption.defaultTranscriptionComplete.id
  @AppStorage("soundTheme") var soundTheme = CuelumeTheme.standard.rawValue
  @AppStorage("audioEngineIdlePolicyRaw") var audioEngineIdlePolicyRaw = AudioEngineIdlePolicy.stopWhenIdle.rawValue
  @AppStorage("audioEngineIdleTimeoutSeconds") var audioEngineIdleTimeoutSeconds = 10
  @AppStorage("selectedInputDeviceUID") var selectedInputDeviceUID = ""
  @AppStorage("selectedInputDeviceName") var selectedInputDeviceName = ""
  @AppStorage("fallbackInputDeviceUID") var fallbackInputDeviceUID = ""
  @AppStorage("fallbackInputDeviceName") var fallbackInputDeviceName = ""
  @AppStorage("notesModeShortcut") var notesModeShortcut = "ctrl+alt+n"
  @AppStorage("previousProfileShortcut") var previousProfileShortcut = "left"
  @AppStorage("nextProfileShortcut") var nextProfileShortcut = "right"

  // MARK: - Assistant

  /// After pasting, watch the text field for a while and keep what the user changes.
  @AppStorage("learnFromEdits") var learnFromEdits = true
  /// With fn, choose the profile from what is on screen (`ProfileRouter`).
  @AppStorage("autoPickProfile") var autoPickProfile = false
  /// The model that writes for the user: compose profiles and drafts.
  @AppStorage("writingModel") var writingModel = AssistantModelOption.defaultWritingValue
  /// Learn how the user writes from History and write in that style (`WritingStyleService`).
  @AppStorage("useWritingStyle") var useWritingStyle = true
  /// Drafts are off until the user turns them on, so their shortcut takes no key by surprise.
  @AppStorage("draftsEnabled") var draftsEnabled = false
  /// Shows a draft reply for the focused text field, and pastes it when pressed again.
  @AppStorage("draftShortcut") var draftShortcut = "ctrl+alt+d"

  /// The draft shortcut while drafts are on, for loading into the shortcut monitor and for
  /// checking other shortcuts against.
  var activeDraftShortcut: String? {
    draftsEnabled && !draftShortcut.isEmpty ? draftShortcut : nil
  }
  /// A dictation that starts with `agentKeyword` is run as a task instead of being pasted.
  @AppStorage("agentsEnabled") var agentsEnabled = false
  @AppStorage("agentKeyword") var agentKeyword = AgentTrigger.defaultKeyword
  @AppStorage("agentModel") var agentModel = AssistantModelOption.defaultAgentValue
  @AppStorage("agentWebSearch") var agentWebSearch = true
  /// Let agents search what the user has dictated before.
  @AppStorage("agentHistoryAccess") var agentHistoryAccess = false
  /// Names of the Shortcuts an agent may run, one per line.
  @AppStorage("agentShortcutNames") var agentShortcutNames = ""
  /// The project folder a programming task is handed off with.
  @AppStorage("agentWorkingDirectory") var agentWorkingDirectory = ""
  @AppStorage("agentCodingHandoff") private var agentCodingHandoffRaw = ""

  /// Where agents send programming tasks. Anyone who installed the script before there was a
  /// choice keeps using it.
  var agentCodingHandoff: CodingHandoff {
    get {
      CodingHandoff(rawValue: agentCodingHandoffRaw)
        ?? (AgentTools.hasHandoffScript ? .script : .off)
    }
    set { agentCodingHandoffRaw = newValue.rawValue }
  }

  var audioEngineIdlePolicy: AudioEngineIdlePolicy {
    get { AudioEngineIdlePolicy(rawValue: audioEngineIdlePolicyRaw) ?? .stopWhenIdle }
    set { audioEngineIdlePolicyRaw = newValue.rawValue }
  }

  // MARK: - Idle Timeout Presets

  /// Slider stops for the engine idle timeout. Non-uniform because fine control only
  /// matters at the short end.
  nonisolated static let audioEngineIdleTimeoutPresets = [
    30, 60, 120, 180, 300, 600, 900, 1200, 1800,
  ]

  nonisolated static func clampedIdleTimeoutSeconds(_ seconds: Int) -> Int {
    guard let minSeconds = audioEngineIdleTimeoutPresets.first,
      let maxSeconds = audioEngineIdleTimeoutPresets.last
    else {
      return seconds
    }
    return max(minSeconds, min(maxSeconds, seconds))
  }

  nonisolated static func idleTimeoutPresetIndex(closestTo seconds: Int) -> Int {
    var bestIndex = 0
    var bestDistance = Int.max
    for (index, preset) in audioEngineIdleTimeoutPresets.enumerated() {
      let distance = abs(preset - seconds)
      if distance < bestDistance {
        bestDistance = distance
        bestIndex = index
      }
    }
    return bestIndex
  }

  nonisolated static func formattedIdleTimeout(seconds: Int) -> String {
    guard seconds >= 60 else { return "\(seconds) sec" }
    let minutes = seconds / 60
    let remainder = seconds % 60
    return remainder == 0 ? "\(minutes) min" : "\(minutes) min \(remainder) sec"
  }
  
  // API key uses lazy loading to avoid immediate keychain access
  var apiKey: String {
    get {
      if !hasLoadedAPIKey {
        loadAPIKeyIfNeeded()
      }
      return cachedAPIKey
    }
    set {
      let oldValue = cachedAPIKey
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      cachedAPIKey = trimmed
      hasLoadedAPIKey = true

      if trimmed != oldValue {
        if trimmed.isEmpty {
          keychainManager.deleteAPIKey()
        } else {
          _ = keychainManager.saveAPIKey(trimmed)
        }
        objectWillChange.send()
      }
    }
  }

  // Computed property for API key status - uses cached value to avoid keychain access
  var hasAPIKey: Bool {
    // If we haven't loaded the key yet, assume we don't have one
    // This prevents keychain access on app startup
    if !hasLoadedAPIKey {
      return false
    }
    return !cachedAPIKey.isEmpty
  }

  private init() {
    // Keys are not loaded here: they wait until needed.
    Self.keepEarlierHistoryDefaults()
  }

  /// History and its recordings were off by default up to 0.0.7. Someone already using Echo
  /// who never touched the switches chose nothing, so updating must not start keeping their
  /// recordings: the old default is written down as their setting. Runs once per install.
  nonisolated static func keepEarlierHistoryDefaults(in defaults: UserDefaults = .standard) {
    let checkedKey = "checkedHistoryDefaults"
    guard !defaults.bool(forKey: checkedKey) else { return }
    defaults.set(true, forKey: checkedKey)
    guard defaults.bool(forKey: "hasCompletedOnboarding") else { return }
    for key in ["enableHistory", "saveAudioWithHistory"] where defaults.object(forKey: key) == nil {
      defaults.set(false, forKey: key)
    }
  }
  
  private func loadAPIKeyIfNeeded() {
    guard !hasLoadedAPIKey else { return }
    
    // Perform migration only once when first accessing the API key
    if !hasMigrated {
      keychainManager.migrateFromUserDefaults()
      hasMigrated = true
    }
    
    // Load API key from keychain
    if let storedKey = keychainManager.getAPIKey() {
      cachedAPIKey = storedKey
    }
    
    hasLoadedAPIKey = true
  }

  func clearAPIKey() {
    cachedAPIKey = ""
    hasLoadedAPIKey = true
    keychainManager.deleteAPIKey()
    objectWillChange.send()
  }
  
  // Force load the API keys when user explicitly needs them (e.g., starting recording)
  func ensureAPIKeyLoaded() {
    if !hasLoadedAPIKey {
      loadAPIKeyIfNeeded()
    }
    loadOpenRouterKeyIfNeeded()
    loadAnthropicKeyIfNeeded()
  }

  // MARK: - OpenRouter API Key

  /// OpenRouter key, used for MAI-Transcribe-2 and Gemini post-processing. Loaded lazily from
  /// the Keychain, like the Groq key.
  var openRouterAPIKey: String {
    get {
      loadOpenRouterKeyIfNeeded()
      return cachedOpenRouterKey
    }
    set {
      loadOpenRouterKeyIfNeeded()
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard trimmed != cachedOpenRouterKey else { return }
      cachedOpenRouterKey = trimmed
      if trimmed.isEmpty {
        keychainManager.deleteAPIKey(for: .openRouter)
      } else {
        _ = keychainManager.saveAPIKey(trimmed, for: .openRouter)
      }
      objectWillChange.send()
    }
  }

  var hasOpenRouterAPIKey: Bool {
    hasLoadedOpenRouterKey && !cachedOpenRouterKey.isEmpty
  }

  private func loadOpenRouterKeyIfNeeded() {
    guard !hasLoadedOpenRouterKey else { return }
    cachedOpenRouterKey = keychainManager.getAPIKey(for: .openRouter) ?? ""
    hasLoadedOpenRouterKey = true
  }

  // MARK: - Anthropic API Key

  /// Anthropic key, used for the assistant's Claude models in place of OpenRouter. Loaded
  /// lazily from the Keychain, like the other keys.
  var anthropicAPIKey: String {
    get {
      loadAnthropicKeyIfNeeded()
      return cachedAnthropicKey
    }
    set {
      loadAnthropicKeyIfNeeded()
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard trimmed != cachedAnthropicKey else { return }
      cachedAnthropicKey = trimmed
      if trimmed.isEmpty {
        keychainManager.deleteAPIKey(for: .anthropic)
      } else {
        _ = keychainManager.saveAPIKey(trimmed, for: .anthropic)
      }
      objectWillChange.send()
    }
  }

  var hasAnthropicAPIKey: Bool {
    hasLoadedAnthropicKey && !cachedAnthropicKey.isEmpty
  }

  private func loadAnthropicKeyIfNeeded() {
    guard !hasLoadedAnthropicKey else { return }
    cachedAnthropicKey = keychainManager.getAPIKey(for: .anthropic) ?? ""
    hasLoadedAnthropicKey = true
  }

  // MARK: - ElevenLabs API Key

  /// ElevenLabs key, used only for live transcription straight to ElevenLabs. Loaded lazily
  /// from the Keychain, like the other keys.
  var elevenLabsAPIKey: String {
    get {
      loadElevenLabsKeyIfNeeded()
      return cachedElevenLabsKey
    }
    set {
      loadElevenLabsKeyIfNeeded()
      let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
      guard trimmed != cachedElevenLabsKey else { return }
      cachedElevenLabsKey = trimmed
      if trimmed.isEmpty {
        keychainManager.deleteSecret(account: KeychainManager.elevenLabsAccount)
      } else {
        _ = keychainManager.saveSecret(trimmed, account: KeychainManager.elevenLabsAccount)
      }
      objectWillChange.send()
    }
  }

  var hasElevenLabsAPIKey: Bool {
    loadElevenLabsKeyIfNeeded()
    return !cachedElevenLabsKey.isEmpty
  }

  private var cachedElevenLabsKey = ""
  private var hasLoadedElevenLabsKey = false

  private func loadElevenLabsKeyIfNeeded() {
    guard !hasLoadedElevenLabsKey else { return }
    cachedElevenLabsKey = keychainManager.getSecret(account: KeychainManager.elevenLabsAccount) ?? ""
    hasLoadedElevenLabsKey = true
  }

  /// The key for a live transcription route, or nil when it has none.
  func liveTranscriptionKey(for route: LiveTranscriptionRoute) -> String? {
    let key: String
    switch route {
    case .openRouter:
      ensureAPIKeyLoaded()
      key = openRouterAPIKey
    case .elevenLabs:
      key = elevenLabsAPIKey
    }
    return key.isEmpty ? nil : key
  }

  /// The key for a provider. Call `ensureAPIKeyLoaded()` first when checking availability.
  func apiKey(for provider: APIProvider) -> String {
    switch provider {
    case .groq: return apiKey
    case .openRouter: return openRouterAPIKey
    case .anthropic: return anthropicAPIKey
    }
  }

  func hasAPIKey(for provider: APIProvider) -> Bool {
    switch provider {
    case .groq: return hasAPIKey
    case .openRouter: return hasOpenRouterAPIKey
    case .anthropic: return hasAnthropicAPIKey
    }
  }

  /// The providers with a saved key. Reads the keys from the Keychain if that has not
  /// happened yet.
  var providersWithKeys: Set<APIProvider> {
    ensureAPIKeyLoaded()
    return Set(APIProvider.allCases.filter(hasAPIKey(for:)))
  }
  
  // MARK: - Security-Scoped Bookmark Management
  
  /// Sets a custom audio storage directory with security-scoped bookmark
  /// - Parameter url: The directory URL to set
  func setAudioStorageDirectory(_ url: URL) {
    // Store the path for display purposes
    audioStoragePath = url.path
    
    // Create and store security-scoped bookmark
    do {
      let bookmarkData = try url.bookmarkData(
        options: [.withSecurityScope],
        includingResourceValuesForKeys: nil,
        relativeTo: nil
      )
      audioStorageBookmark = bookmarkData
      print("SettingsManager: Saved security-scoped bookmark for \(url.path)")
    } catch {
      print("SettingsManager: Failed to create security-scoped bookmark: \(error)")
      // Clear bookmark on failure but keep path for display
      audioStorageBookmark = Data()
    }
  }
  
  /// Resolves the security-scoped bookmark to access the custom directory
  /// - Returns: The resolved URL if bookmark is valid, nil otherwise
  /// - Note: This method does NOT start security-scoped resource access. Use withSecurityScopedAccess() for file operations.
  func resolveAudioStorageDirectory() -> URL? {
    guard !audioStorageBookmark.isEmpty else {
      return nil
    }

    do {
      var isStale = false
      let resolvedURL = try URL(
        resolvingBookmarkData: audioStorageBookmark,
        options: [.withSecurityScope],
        relativeTo: nil,
        bookmarkDataIsStale: &isStale
      )

      if isStale {
        print("SettingsManager: Security-scoped bookmark is stale, clearing")
        audioStorageBookmark = Data()
        return nil
      }

      print("SettingsManager: Resolved security-scoped bookmark to \(resolvedURL.path)")
      return resolvedURL

    } catch {
      print("SettingsManager: Failed to resolve security-scoped bookmark: \(error)")
      audioStorageBookmark = Data()
      return nil
    }
  }

  /// Executes a closure with security-scoped access to the custom directory
  /// - Parameter operation: The closure to execute with the directory URL
  /// - Returns: The result of the operation, or nil if bookmark resolution fails
  /// - Note: Properly manages startAccessingSecurityScopedResource/stopAccessingSecurityScopedResource lifecycle
  func withSecurityScopedAccess<T>(_ operation: (URL) throws -> T) rethrows -> T? {
    guard let url = resolveAudioStorageDirectory() else {
      return nil
    }

    // Start accessing the security-scoped resource
    guard url.startAccessingSecurityScopedResource() else {
      print("SettingsManager: Failed to start accessing security-scoped resource")
      return nil
    }

    // Ensure we always stop accessing the resource when done
    defer {
      url.stopAccessingSecurityScopedResource()
    }

    return try operation(url)
  }
  
  /// Clears the custom audio storage directory and bookmark
  func clearAudioStorageDirectory() {
    audioStoragePath = ""
    audioStorageBookmark = Data()
  }
}
