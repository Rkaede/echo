import Combine
import Foundation

/// The profile open on the Profiles page. Changes are saved as they are made, so there is no
/// Save button. Shared, so a change still reaches the database when the window closes or shows
/// another page straight after it.
@MainActor
final class ProfileEditing: ObservableObject {
  static let shared = ProfileEditing()

  /// The open profile, with any change not saved yet.
  @Published private(set) var profile: Profile?
  /// Why the last change is not saved, such as a name another profile has.
  @Published private(set) var problem: String?
  /// A profile just made, whose name field takes the keyboard when it opens.
  @Published var newProfileID: String?

  /// The open profile as it is in the database.
  private var saved: Profile?
  private var pause: Task<Void, Never>?
  private var saving: Task<Void, Never>?
  private let service = ProfilesService.shared
  private var observer: AnyCancellable?

  private init() {
    observer = service.$profiles.sink { [weak self] in self?.follow($0) }
  }

  func select(_ id: String) {
    guard id != profile?.id, let next = service.profiles.first(where: { $0.id == id }) else {
      return
    }
    pause?.cancel()
    saveNow()
    open(next)
  }

  /// Takes a change from the editor and saves it once there has been no other for half a second,
  /// so typing a name or a prompt is not a write for every key.
  func edit(_ edited: Profile) {
    // A control of the profile shown before this one may report back late.
    guard edited.id == profile?.id, edited != profile else { return }
    var edited = edited
    // Only an enabled profile can be the default.
    if !edited.isEnabled { edited.isDefault = false }
    profile = edited
    pause?.cancel()
    pause = Task {
      try? await Task.sleep(for: .milliseconds(500))
      guard !Task.isCancelled else { return }
      saveNow()
    }
  }

  /// Saves any change still waiting, and returns once it is in the database.
  func save() async {
    pause?.cancel()
    saveNow()
    await saving?.value
  }

  private func saveNow() {
    guard let edited = profile, let saved else { return }
    guard edited != saved else {
      problem = nil
      return
    }
    let earlier = saving
    saving = Task {
      await earlier?.value
      let latest = self.saved?.id == saved.id ? self.saved : nil
      let problem = await write(edited, over: latest ?? saved)
      if profile?.id == edited.id { self.problem = problem }
    }
  }

  /// Saves the profile and returns what could not be saved, if anything. A name or prompt that is
  /// not allowed keeps its old value, so the other changes are saved all the same.
  private func write(_ edited: Profile, over saved: Profile) async -> String? {
    var profile = edited
    profile.updatedAt = Date()
    var problem: String?
    // Each pass puts back one setting, and there are three that can be put back.
    for _ in 0...3 {
      do {
        try await service.update(profile: profile)
        return problem
      } catch {
        problem = problem ?? error.localizedDescription
        switch error as? ProfileValidationError {
        case .invalidTitle, .duplicateTitle: profile.title = saved.title
        case .invalidPromptPlaceholders: profile.postProcessingPrompt = saved.postProcessingPrompt
        case .reservedShortcut, .duplicateShortcut, .invalidShortcut:
          profile.shortcut = saved.shortcut
        default: return problem
        }
      }
    }
    return problem
  }

  /// Keeps up with the saved profiles: the open one may have just been saved, tuned, made the
  /// default or deleted.
  private func follow(_ profiles: [Profile]) {
    guard let saved, let edited = profile,
      let current = profiles.first(where: { $0.id == saved.id })
    else {
      if let first = profiles.first { open(first) }
      return
    }
    let latest = Self.cleaned(current)
    self.saved = latest
    let merged = Self.merge(edited, changedFrom: saved, onto: latest)
    if merged != edited { profile = merged }
  }

  private func open(_ next: Profile) {
    let next = Self.cleaned(next)
    saved = next
    profile = next
    problem = nil
  }

  /// The editor's unsaved changes on top of a newer saved version. Settings that something other
  /// than the editor can change follow the newer version unless the editor changed them too.
  nonisolated static func merge(
    _ edited: Profile, changedFrom saved: Profile, onto latest: Profile
  ) -> Profile {
    guard edited != saved else { return latest }
    var merged = edited
    merged.updatedAt = latest.updatedAt
    if edited.postProcessingPrompt == saved.postProcessingPrompt {
      merged.postProcessingPrompt = latest.postProcessingPrompt
    }
    if edited.isDefault == saved.isDefault { merged.isDefault = latest.isDefault }
    if edited.isEnabled == saved.isEnabled { merged.isEnabled = latest.isEnabled }
    return merged
  }

  /// Replaces what the editor has no control for: icon colours, and a clean-up model Echo no
  /// longer offers. Not a change in itself, so looking at a profile never writes it.
  private static func cleaned(_ profile: Profile) -> Profile {
    var profile = profile
    profile.iconColor = nil
    let model = profile.postProcessingModel.trimmingCharacters(in: .whitespacesAndNewlines)
    if !PostProcessingModelOption.allOptions.contains(where: { $0.value == model }) {
      let settings = SettingsManager.shared
      settings.ensureAPIKeyLoaded()
      profile.postProcessingModel = PostProcessingModelOption.defaultOption(
        hasGroqKey: settings.hasAPIKey, hasOpenRouterKey: settings.hasOpenRouterAPIKey
      ).value
    }
    return profile
  }
}
