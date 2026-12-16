import AppKit
import SwiftUI

/// Profiles: a list on the left, and the settings of the one picked on the right, like History.
/// Changes are saved as they are made.
struct ProfilesView: View {
  @ObservedObject private var editing = ProfileEditing.shared
  @ObservedObject private var service = ProfilesService.shared
  @State private var showsAdvanced = false
  @State private var errorMessage: String?
  @State private var isResettingProfiles = false
  @State private var isShowingResetConfirmation = false
  @State private var profilePendingDeletion: Profile?

  /// From the list column's edges to its buttons and rows, as in History.
  private static let listInset: CGFloat = 10

  var body: some View {
    HSplitView {
      // Split view panes are inset for the window's hidden title bar again, so each has to
      // ignore it for the columns to reach the top.
      listColumn
        .ignoresSafeArea()
        .frame(minWidth: 230, idealWidth: 270, maxWidth: 270, maxHeight: .infinity)
        .background(MainPageLayout.pageBackground)

      detailColumn
        .ignoresSafeArea()
        .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        .background(MainPageLayout.pageBackground)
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

  // MARK: - List

  private var listColumn: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        Spacer()
        moreMenu
        RoundIconButton(systemImage: "plus", label: "New Profile", action: addProfile)
      }
      .pageHeaderRow(inset: Self.listInset)

      ScrollView {
        VStack(spacing: 2) {
          ForEach(service.profiles) { profile in
            ProfileRow(profile: profile, isSelected: profile.id == editing.profile?.id) {
              editing.select(profile.id)
            }
            .contextMenu { contextMenu(for: profile) }
          }
        }
        .padding(.horizontal, Self.listInset)
        .padding(.bottom, Self.listInset)
      }
    }
  }

  private var moreMenu: some View {
    Menu {
      Button("Configure Shortcuts…") { MainWindowModel.shared.showSettings(.shortcuts) }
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
    Button("Set Default") { change { try await service.setDefault(profile.id) } }
      .disabled(!profile.isEnabled || profile.isDefault)
    Button("Duplicate") { duplicateProfile(profile) }
    if profile.isEnabled {
      Button("Disable") { setEnabled(profile, false) }
    } else {
      Button("Enable") { setEnabled(profile, true) }
    }
    Divider()
    Button("Delete…", role: .destructive) { profilePendingDeletion = profile }
      .disabled(isOnlyProfile)
  }

  private var isOnlyProfile: Bool { service.profiles.count == 1 }

  // MARK: - Settings of the open profile

  @ViewBuilder
  private var detailColumn: some View {
    if let profile = editing.profile {
      VStack(spacing: 0) {
        detailHeader(for: profile)

        ProfileEditor(
          profile: Binding(
            // Controls of the profile shown before this one can still read theirs.
            get: { editing.profile.flatMap { $0.id == profile.id ? $0 : nil } ?? profile },
            set: { editing.edit($0) }),
          showsAdvanced: $showsAdvanced)
          .id(profile.id)
      }
    } else {
      Color.clear
    }
  }

  private func detailHeader(for profile: Profile) -> some View {
    HStack(spacing: 8) {
      Text(profile.title)
        .font(.title3.weight(.semibold))
        .lineLimit(1)

      Spacer(minLength: 12)

      // Up here, so it has a place of its own and the settings under it stay still.
      if let problem = editing.problem {
        Label("Not saved. \(problem)", systemImage: "exclamationmark.triangle.fill")
          .font(.caption)
          .foregroundStyle(.red)
          .lineLimit(2)
          // Two lines of this fit the row and leave space for the title.
          .frame(width: 170, alignment: .leading)
      }

      RoundIconButton(systemImage: "plus.square.on.square", label: "Duplicate") {
        duplicateProfile(profile)
      }
      RoundIconButton(systemImage: "trash", label: "Delete") {
        profilePendingDeletion = profile
      }
      .disabled(isOnlyProfile)
    }
    .formHeaderRow()
  }

  // MARK: - Changes

  private func addProfile() {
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
      title: freeTitle("New Profile"),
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
    create(profile)
  }

  private func duplicateProfile(_ profile: Profile) {
    var copy = profile
    copy.title = freeTitle(profile.title + " Copy")
    copy.shortcut = nil
    copy.isDefault = false
    copy.iconColor = nil
    create(copy)
  }

  /// Saves a new profile and opens it with its name ready to type over.
  private func create(_ profile: Profile) {
    change {
      let id = try await service.create(from: profile)
      editing.newProfileID = id
      editing.select(id)
    }
  }

  private func freeTitle(_ title: String) -> String {
    ProfileSummary.freeTitle(title, taken: service.profiles.map(\.title))
  }

  private func setEnabled(_ profile: Profile, _ enabled: Bool) {
    change {
      guard var updated = service.profiles.first(where: { $0.id == profile.id }) else { return }
      updated.isEnabled = enabled
      if !enabled { updated.isDefault = false }
      updated.updatedAt = Date()
      try await service.update(profile: updated)
    }
  }

  private func deleteProfile(_ profile: Profile) {
    if editing.profile?.id == profile.id {
      // Move to the next row down, or the one above when the last row goes.
      let rows = service.profiles
      if let index = rows.firstIndex(where: { $0.id == profile.id }) {
        let neighbour = rows.indices.contains(index + 1) ? rows[index + 1] : rows[..<index].last
        if let neighbour { editing.select(neighbour.id) }
      }
    }
    change { try await service.remove(id: profile.id) }
  }

  private func performProfileReset() {
    guard !isResettingProfiles else { return }
    isResettingProfiles = true
    change {
      defer { isResettingProfiles = false }
      try await service.resetToDefaults()
    }
  }

  /// Runs a change to the saved profiles, after any change still being typed, and shows what
  /// went wrong if it fails.
  private func change(_ body: @escaping @MainActor () async throws -> Void) {
    Task {
      await editing.save()
      do {
        try await body()
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }
}

/// One profile in the list: its icon, name and shortcut, then what it transcribes with and does
/// with the text.
private struct ProfileRow: View {
  let profile: Profile
  let isSelected: Bool
  let select: () -> Void
  @State private var isHovering = false

  var body: some View {
    Button(action: select) {
      HStack(spacing: 10) {
        ProfileListIconView(iconName: profile.iconName, colorToken: nil)

        VStack(alignment: .leading, spacing: 3) {
          HStack(spacing: 6) {
            Text(profile.title)
              .fontWeight(.medium)
              .lineLimit(1)
            Spacer(minLength: 4)
            if let shortcut = profile.shortcut, !shortcut.isEmpty {
              Text(ShortcutRecorderView.displayText(for: shortcut))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
            }
          }
          Text(ProfileSummary.row(for: profile))
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
        }
      }
      .opacity(profile.isEnabled ? 1 : 0.5)
      .padding(.horizontal, 10)
      .padding(.vertical, 9)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(fillOpacity)))
      .contentShape(RoundedRectangle(cornerRadius: 8))
    }
    .buttonStyle(.plain)
    .onHover { isHovering = $0 }
    .accessibilityLabel(profile.title)
    .accessibilityValue(ProfileSummary.row(for: profile))
    .accessibilityAddTraits(isSelected ? [.isSelected] : [])
  }

  private var fillOpacity: Double {
    if isSelected { return 0.09 }
    return isHovering ? 0.05 : 0
  }
}

// MARK: - Editor

/// A profile's settings, as cards: its name and what starts it, how it transcribes, then what it
/// does with the text. The rest waits under Advanced settings, closed until asked for.
private struct ProfileEditor: View {
  @Binding var profile: Profile
  @Binding var showsAdvanced: Bool
  @ObservedObject private var settings = SettingsManager.shared
  @FocusState private var isNaming: Bool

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
              .focused($isNaming)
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

      if showsAdvanced && hasAdvancedRows {
        Section { statusRows }
      }
    }
    .formStyle(.grouped)
    .scrollContentBackground(.hidden)
    .onAppear {
      settings.ensureAPIKeyLoaded()
      let editing = ProfileEditing.shared
      if editing.newProfileID == profile.id {
        editing.newProfileID = nil
        isNaming = true
      }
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
    let items = ProfileSummary.advancedItems(for: profile)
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
    // There is always a default, so it moves by turning this on in another profile.
    Toggle("Default profile", isOn: $profile.isDefault)
      .disabled(!profile.isEnabled || profile.isDefault)
      .help(profile.isDefault ? "Turn this on in another profile to change the default" : "")
    Toggle("Enabled", isOn: $profile.isEnabled)
  }

  @ViewBuilder
  private var advancedRows: some View {
    if cleansUp {
      Toggle(isOn: $profile.usesScreenContext) {
        Text("Use what is on screen")
        Text("Spells names and terms the way they appear there")
      }

      ProfileTuningRows(profile: $profile, settings: settings)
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
        // Changes save at once, so a shortcut that is turned down leaves the old one in place.
        if !isBlocked { profile.shortcut = recorded }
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
