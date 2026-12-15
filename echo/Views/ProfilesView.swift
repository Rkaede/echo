import AppKit
import SwiftUI

/// Profiles: one row per profile, and the editor for the one being changed.
struct ProfilesView: View {
  @ObservedObject private var model = MainWindowModel.shared
  @ObservedObject private var service = ProfilesService.shared
  @State private var errorMessage: String?
  @State private var isResettingProfiles = false
  @State private var isShowingResetConfirmation = false
  @State private var profilePendingDeletion: Profile?

  var body: some View {
    Group {
      if let draft = model.draft {
        ProfileDetailView(
          profile: draftBinding(fallback: draft.profile),
          showsAdvanced: Binding(
            get: { model.draft?.showsAdvanced ?? false },
            set: { model.draft?.showsAdvanced = $0 }),
          isNewDraft: draft.isNew,
          onBack: { model.draft = nil },
          onSave: saveDraft,
          onDuplicate: {
            duplicateProfile(draft.profile)
            model.draft = nil
          },
          onDelete: {
            deleteProfile(draft.profile)
            model.draft = nil
          }
        )
      } else {
        list
      }
    }
    .task {
      // Ensure we have the latest data when this view appears
      await service.load()
    }
    // An alert rather than a line of text, so nothing on the page moves when one appears.
    .alert(
      errorMessage ?? "",
      isPresented: Binding(
        get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
    ) {
      Button("OK") {}
    }
  }

  // MARK: - List

  private var list: some View {
    VStack(alignment: .leading, spacing: 0) {
      PageHeader("Profiles") {
        HStack(spacing: 8) {
          moreMenu
          RoundIconButton(systemImage: "plus", label: "New Profile", action: startNewProfile)
        }
      }

      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(service.profiles) { profile in
            ProfileRow(profile: profile) { startEditing(profile: profile) }
              .contextMenu { contextMenu(for: profile) }
          }

          SettingsCaption(
            "Each row shows what the profile transcribes with and how the text is cleaned up.")
            .padding(.horizontal, 4)
            .padding(.top, 6)
        }
        .padding(.horizontal, MainPageLayout.inset)
        .padding(.top, MainPageLayout.contentTop)
        .padding(.bottom, 24)
      }
    }
    .confirmationDialog(
      "Reset Profiles?",
      isPresented: $isShowingResetConfirmation,
      titleVisibility: .visible
    ) {
      Button("Reset Profiles", role: .destructive) {
        performProfileReset()
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "This will replace your current profiles with the defaults. App assignments and custom settings will be lost."
      )
    }
    .confirmationDialog(
      "Delete “\(profilePendingDeletion?.title ?? "")”?",
      isPresented: Binding(
        get: { profilePendingDeletion != nil }, set: { if !$0 { profilePendingDeletion = nil } }),
      titleVisibility: .visible,
      presenting: profilePendingDeletion
    ) { profile in
      Button("Delete Profile", role: .destructive) { deleteProfile(profile) }
      Button("Cancel", role: .cancel) {}
    }
  }

  private var moreMenu: some View {
    Menu {
      Button("Configure Shortcuts…") { model.showSettings(.shortcuts) }
      Divider()
      Button("Reset to Defaults…") { isShowingResetConfirmation = true }
        .disabled(service.profiles.isEmpty || isResettingProfiles)
    } label: {
      RoundIcon(systemImage: "ellipsis")
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("More")
    .help("More")
  }

  @ViewBuilder
  private func contextMenu(for profile: Profile) -> some View {
    Button("Edit") { startEditing(profile: profile) }
    Button("Set Default") { Task { try? await service.setDefault(profile.id) } }
      .disabled(!profile.isEnabled || profile.isDefault)
    Button("Duplicate") { duplicateProfile(profile) }
    if profile.isEnabled {
      Button("Disable") { setEnabled(profile, false) }
    } else {
      Button("Enable") { setEnabled(profile, true) }
    }
    Divider()
    Button("Delete…", role: .destructive) { profilePendingDeletion = profile }
  }

  // MARK: - Editing

  private func startNewProfile() {
    let now = Date()
    let settings = SettingsManager.shared
    settings.ensureAPIKeyLoaded()
    let defaultTranscriptionModel = TranscriptionData.newProfileModel(
      selected: settings.selectedModel,
      hasGroqKey: settings.hasAPIKey,
      hasOpenRouterKey: settings.hasOpenRouterAPIKey
    )
    let defaultPostProcessingModel =
      PostProcessingModelOption.defaultOption(
        hasGroqKey: settings.hasAPIKey,
        hasOpenRouterKey: settings.hasOpenRouterAPIKey
      ).value

    let profile = Profile(
      id: UUID().uuidString,
      title: "New Profile",
      isDefault: service.profiles.isEmpty,
      isEnabled: true,
      shortcut: nil,
      transcriptionModel: defaultTranscriptionModel,
      postProcessingEnabled: false,
      postProcessingPrompt: PostProcessingData.defaultPrompt,
      postProcessingModel: defaultPostProcessingModel,
      iconName: nil,
      iconColor: nil,
      createdAt: now,
      updatedAt: now
    )
    model.draft = ProfileDraft(profile: profile, isNew: true)
  }

  private func startEditing(profile: Profile) {
    var profile = profile
    profile.iconColor = nil
    model.draft = ProfileDraft(profile: profile, isNew: false)
  }

  private func saveDraft() {
    guard var draft = model.draft else { return }
    draft.profile.iconColor = nil
    model.draft = draft
    Task {
      do {
        if draft.isNew {
          try await service.create(from: draft.profile)
        } else {
          try await service.update(profile: draft.profile)
        }
        model.draft = nil
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  /// The draft's profile; `fallback` covers the moment after the editor closes, when the
  /// editor's last render may still read it.
  private func draftBinding(fallback: Profile) -> Binding<Profile> {
    Binding(
      get: { model.draft?.profile ?? fallback },
      set: { profile in
        model.draft?.profile = profile
        model.draft?.profile.updatedAt = Date()
      }
    )
  }

  // MARK: - Changes from the list

  private func duplicateProfile(_ profile: Profile) {
    Task {
      do {
        var copy = profile
        copy.title = profile.title + " Copy"
        copy.shortcut = nil
        copy.isDefault = false
        copy.iconColor = nil
        try await service.create(from: copy)
      } catch { errorMessage = error.localizedDescription }
    }
  }

  private func setEnabled(_ profile: Profile, _ enabled: Bool) {
    Task {
      do {
        var updated = profile
        updated.isEnabled = enabled
        if !enabled { updated.isDefault = false }
        updated.updatedAt = Date()
        try await service.update(profile: updated)
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  private func deleteProfile(_ profile: Profile) {
    Task {
      do {
        try await service.remove(id: profile.id)
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  private func performProfileReset() {
    guard !isResettingProfiles else { return }
    isShowingResetConfirmation = false
    isResettingProfiles = true
    Task { @MainActor in
      do {
        try await service.resetToDefaults()
        errorMessage = nil
      } catch {
        errorMessage = error.localizedDescription
      }
      isResettingProfiles = false
    }
  }
}

/// One profile in the list: its icon and name, what it transcribes with and does with the
/// text, and its shortcut. Clicking it opens the editor.
private struct ProfileRow: View {
  let profile: Profile
  let open: () -> Void
  @State private var isHovering = false

  var body: some View {
    Button(action: open) {
      HStack(spacing: 12) {
        ProfileListIconView(iconName: profile.iconName, colorToken: nil)
          .opacity(profile.isEnabled ? 1 : 0.4)

        Text(profile.title)
          .fontWeight(.medium)
          .foregroundStyle(profile.isEnabled ? .primary : .secondary)
          .lineLimit(1)
          .layoutPriority(1)

        if profile.isDefault {
          ProfileTag(title: "Default", foreground: Self.defaultInk, background: Self.defaultTint)
        }
        if !profile.isEnabled {
          ProfileTag(
            title: "Disabled", foreground: .secondary, background: Color.primary.opacity(0.07))
        }

        Spacer(minLength: 12)

        Text(ProfileSummary.line(for: profile))
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)

        if let shortcut = profile.shortcut, !shortcut.isEmpty {
          Text(ShortcutRecorderView.displayText(for: shortcut))
            .font(.caption)
            .foregroundStyle(Color.primary.opacity(0.75))
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.07)))
            .fixedSize()
            .opacity(profile.isEnabled ? 1 : 0.5)
        }
      }
      .padding(.horizontal, 14)
      .frame(minHeight: 52)
      .background(
        RoundedRectangle(cornerRadius: MainPageLayout.cardRadius, style: .continuous)
          .fill(Color.primary.opacity(isHovering ? 0.035 : 0))
      )
      .mainCard()
      .contentShape(RoundedRectangle(cornerRadius: MainPageLayout.cardRadius))
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
    .accessibilityLabel(profile.title)
    .accessibilityValue(accessibilityValue)
  }

  private var accessibilityValue: String {
    var parts: [String] = []
    if profile.isDefault { parts.append("Default") }
    if !profile.isEnabled { parts.append("Disabled") }
    parts.append(ProfileSummary.line(for: profile))
    return parts.joined(separator: ", ")
  }

  private static let defaultInk = Color(
    light: NSColor(red: 0.12, green: 0.42, blue: 0.2, alpha: 1),
    dark: NSColor(red: 0.55, green: 0.85, blue: 0.62, alpha: 1))
  private static let defaultTint = Color(
    light: NSColor(red: 0.89, green: 0.95, blue: 0.9, alpha: 1),
    dark: NSColor(red: 0.3, green: 0.75, blue: 0.4, alpha: 0.18))
}

private struct ProfileTag: View {
  let title: String
  let foreground: Color
  let background: Color

  var body: some View {
    Text(title)
      .font(.caption.weight(.medium))
      .foregroundStyle(foreground)
      .padding(.horizontal, 7)
      .frame(height: 20)
      .background(RoundedRectangle(cornerRadius: 5).fill(background))
      .fixedSize()
  }
}

// MARK: - Editor

/// One profile being edited: a title bar with Back and Save, then its settings.
struct ProfileDetailView: View {
  @Binding var profile: Profile
  @Binding var showsAdvanced: Bool
  let isNewDraft: Bool
  let onBack: () -> Void
  let onSave: () -> Void
  let onDuplicate: () -> Void
  let onDelete: () -> Void
  @State private var isConfirmingDelete = false

  var body: some View {
    VStack(spacing: 0) {
      titleBar

      ProfileEditor(
        profile: $profile, showsAdvanced: $showsAdvanced, isNewDraft: isNewDraft,
        onDuplicate: onDuplicate, onDelete: { isConfirmingDelete = true })
    }
    .onChange(of: profile.isEnabled) { _, enabled in
      // Only an enabled profile can be the default.
      if !enabled {
        profile.isDefault = false
      }
    }
    .confirmationDialog(
      "Delete “\(profile.title)”?",
      isPresented: $isConfirmingDelete,
      titleVisibility: .visible
    ) {
      Button("Delete Profile", role: .destructive, action: onDelete)
      Button("Cancel", role: .cancel) {}
    }
  }

  private var titleBar: some View {
    PageHeader(isNewDraft ? "New profile" : "Edit profile", onBack: onBack) {
      Button(action: onSave) {
        Text("Save").frame(minWidth: 44)
      }
      .buttonStyle(SettingsButton())
      .settingsButtonStyle(.primary)
      .keyboardShortcut(.defaultAction)
    }
  }
}

/// A profile's settings, as cards: its name and what starts it, how it transcribes, then what it
/// does with the text. The rest waits under Advanced settings, closed until asked for.
private struct ProfileEditor: View {
  @Binding var profile: Profile
  @Binding var showsAdvanced: Bool
  let isNewDraft: Bool
  let onDuplicate: () -> Void
  let onDelete: () -> Void
  @ObservedObject private var settings = SettingsManager.shared

  private let postProcessingOptions = PostProcessingModelOption.allOptions

  private var selectedPostProcessingOption: PostProcessingModelOption? {
    postProcessingOptions.first { $0.value == profile.postProcessingModel }
      ?? PostProcessingModelOption.recommendedOption
  }

  /// Screen reading and learning only change the clean-up, so they show only with it on.
  private var cleansUp: Bool { profile.mode == .dictate && profile.postProcessingEnabled }

  /// The live configuration when ElevenLabs could tidy its text.
  private var tidyConfig: LiveTranscriptionConfig? {
    guard let config = profile.liveTranscriptionConfig, config.route == .elevenLabs else {
      return nil
    }
    return config
  }

  private var hasAdvancedRows: Bool {
    cleansUp || tidyConfig != nil || settings.autoPickProfile
  }

  var body: some View {
    Form {
      Section {
        LabeledContent("Name") {
          HStack(spacing: 8) {
            IconPickerView(iconName: $profile.iconName, colorToken: nil, compact: true)
            TextField("Name", text: $profile.title)
              .labelsHidden()
              .textFieldStyle(.roundedBorder)
              // A form aligns its fields' text to the right.
              .multilineTextAlignment(.leading)
              .frame(width: 200)
          }
        }

        Picker(selection: $profile.mode) {
          ForEach(ProfileMode.allCases) { mode in
            Text(mode.label).tag(mode)
          }
        } label: {
          Text("Mode")
          Text(profile.mode.explanation)
        }
        .pickerStyle(.segmented)

        ProfileShortcutRow(profile: $profile)
      }

      Section {
        ProfileTranscriptionRows(profile: $profile, settings: settings)
      }

      Section {
        if profile.mode == .compose {
          ProfileWritingRows(profile: $profile, settings: settings)
        } else {
          cleanupRows
        }
      }

      // The disclosure heads the first card it opens, so closed it is a line on its own.
      Section {
        if showsAdvanced {
          if hasAdvancedRows { advancedRows } else { statusRows }
        }
      } header: {
        advancedToggle
      }

      if showsAdvanced {
        if hasAdvancedRows {
          Section { statusRows }
        }

        if !isNewDraft {
          Section {
            LabeledContent("Duplicate or delete this profile") {
              HStack(spacing: 8) {
                Button("Duplicate", action: onDuplicate)
                Button(role: .destructive, action: onDelete) {
                  Text("Delete…").foregroundStyle(.red)
                }
              }
            }
          }
        }
      }
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
    .onAppear {
      settings.ensureAPIKeyLoaded()
      profile.iconColor = nil
      useDefaultCleanupModelIfUnknown()
    }
    .onChange(of: profile.postProcessingEnabled) { _, enabled in
      if enabled { useDefaultCleanupModelIfUnknown() }
    }
  }

  @ViewBuilder
  private var cleanupRows: some View {
    Toggle("Clean up with AI", isOn: $profile.postProcessingEnabled)

    if profile.postProcessingEnabled {
      Picker("Clean-up model", selection: $profile.postProcessingModel) {
        ForEach(postProcessingOptions, id: \.value) { option in
          Text(pickerLabel(for: option))
            .tag(option.value)
            .disabled(option.disabled)
        }
      }
      .pickerStyle(.menu)
      .help(selectedPostProcessingOption?.description ?? "")

      if let option = selectedPostProcessingOption {
        MissingKeyNote(provider: option.provider, settings: settings)
      }

      ProfileTextEditor(text: $profile.postProcessingPrompt, minHeight: 112)
        .accessibilityLabel("Clean-up prompt")
        .help(
          "Sent as system instructions with the transcript as the user message. Include {{TRANSCRIPTION}} to embed the transcript inline instead."
        )
    }
  }

  /// Opens and closes the advanced settings. Closed, it lists what is on under it.
  private var advancedToggle: some View {
    let items = ProfileSummary.advancedItems(for: profile, isNewDraft: isNewDraft)
    return Button {
      withAnimation(.easeInOut(duration: 0.15)) { showsAdvanced.toggle() }
    } label: {
      HStack(spacing: 8) {
        Image(systemName: "chevron.right")
          .font(.system(size: 10, weight: .semibold))
          .foregroundStyle(.secondary)
          .rotationEffect(.degrees(showsAdvanced ? 90 : 0))
          .frame(width: 12)
        Text("Advanced settings")
          .fontWeight(.medium)
          .foregroundStyle(Color.primary.opacity(0.8))
        if !showsAdvanced && !items.isEmpty {
          Text(items.joined(separator: ", "))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }
      .font(.body)
      .padding(.vertical, 4)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityValue(
      showsAdvanced ? "Expanded" : (["Collapsed"] + items).joined(separator: ", "))
  }

  @ViewBuilder
  private var statusRows: some View {
    Toggle("Default profile", isOn: $profile.isDefault)
      .disabled(!profile.isEnabled)
    Toggle("Enabled", isOn: $profile.isEnabled)
  }

  @ViewBuilder
  private var advancedRows: some View {
    if cleansUp {
      Toggle(isOn: $profile.usesScreenContext) {
        Text("Use what is on screen")
        Text("Spells names and terms the way they appear there")
      }

      // Tuning reads the profile's saved history, so a new one has nothing to tune yet.
      if !isNewDraft {
        ProfileTuningRows(profile: $profile, settings: settings)
      }
    }

    if let tidyConfig {
      ProfileTidyToggle(profile: $profile, config: tidyConfig)
    }

    // Only asked for once the setting that uses it is on.
    if settings.autoPickProfile {
      TextField(
        text: $profile.routingHint, prompt: Text("Slack and Messages, short casual replies")
      ) {
        Text("Use when")
        Text("Lets Echo pick this profile from what is on screen")
      }
      .autocorrectionDisabled()
    }
  }

  private func useDefaultCleanupModelIfUnknown() {
    let trimmed = profile.postProcessingModel.trimmingCharacters(in: .whitespacesAndNewlines)
    if trimmed.isEmpty || !postProcessingOptions.contains(where: { $0.value == trimmed }) {
      profile.postProcessingModel = PostProcessingModelOption.defaultOption(
        hasGroqKey: settings.hasAPIKey,
        hasOpenRouterKey: settings.hasOpenRouterAPIKey
      ).value
    }
  }

  private func pickerLabel(for option: PostProcessingModelOption) -> String {
    let label = "\(option.label) · \(option.provider.displayName)"
    if let badge = option.badge, !badge.isEmpty {
      return "\(label) (\(badge))"
    }
    return label
  }
}

/// The profile's shortcut. Suggests free ones while it has none, and says what is wrong with one
/// as soon as it is recorded.
private struct ProfileShortcutRow: View {
  @Binding var profile: Profile
  @State private var systemShortcuts: [ShortcutUtils.ParsedShortcut] = []
  /// The last shortcut recorded, when it was turned down.
  @State private var rejected: String?

  private var uses: [ShortcutUse] { ShortcutUse.current(excludingProfile: profile.id) }

  private var checked: (shortcut: String, problem: ShortcutProblem)? {
    guard let shortcut = rejected ?? profile.shortcut, !shortcut.isEmpty,
      let problem = ShortcutAdvisor.problem(with: shortcut, uses: uses, system: systemShortcuts)
    else { return nil }
    return (shortcut, problem)
  }

  private var shortcut: Binding<String?> {
    Binding(
      get: { profile.shortcut },
      set: { recorded in
        let problem = recorded.flatMap {
          ShortcutAdvisor.problem(with: $0, uses: uses, system: systemShortcuts)
        }
        let isBlocked = problem?.isBlocking == true
        rejected = isBlocked ? recorded : nil
        profile.shortcut = isBlocked ? nil : recorded
      })
  }

  var body: some View {
    LabeledContent {
      ShortcutRecorderView(
        shortcut: shortcut,
        suggestions: ShortcutAdvisor.suggestions(
          for: profile.title, uses: uses, system: systemShortcuts)
      )
      .frame(width: 160)
    } label: {
      Text("Keyboard shortcut")
      if let checked {
        Text(checked.problem.message(for: checked.shortcut))
          .foregroundStyle(checked.problem.isBlocking ? .red : .orange)
      } else {
        Text("Start a recording with this profile")
      }
    }
    .onAppear { systemShortcuts = ShortcutAdvisor.systemShortcuts() }
  }
}

/// Warns when the selected model's provider has no API key saved.
struct MissingKeyNote: View {
  let provider: APIProvider
  @ObservedObject var settings: SettingsManager

  var body: some View {
    if settings.apiKey(for: provider).isEmpty {
      SettingsWarning("Add your \(provider.displayName) API key in Providers settings to use this model.")
    }
  }
}

#Preview {
  ProfilesView()
    .frame(width: 770, height: Constants.Windows.mainHeight)
}
