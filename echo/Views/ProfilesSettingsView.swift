import Foundation
import SwiftUI

#if canImport(AppKit)
  import AppKit
#elseif canImport(UIKit)
  import UIKit
#endif

struct ProfilesSettingsView: View {
  var onOpenShortcuts: (() -> Void)? = nil
  // Use ObservedObject for a shared singleton
  @ObservedObject private var service = ProfilesService.shared
  @State private var errorMessage: String?
  // Draft editor state
  @State private var draft: Profile? = nil
  @State private var isNewDraft: Bool = false
  @State private var originalProfile: Profile? = nil
  @State private var isResettingProfiles: Bool = false
  @State private var isShowingResetConfirmation: Bool = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let binding = bindingForDraft() {
        ProfileDetailView(
          profile: binding,
          isNewDraft: isNewDraft,
          errorMessage: errorMessage,
          onBack: cancelEditing,
          onSave: saveDraft,
          onDuplicate: {
            duplicateProfile(binding.wrappedValue)
            cancelEditing()
          },
          onDelete: {
            deleteProfile(binding.wrappedValue)
            cancelEditing()
          }
        )
      } else {
        // List-only view (use Form to avoid nested ScrollView issues)
        VStack(spacing: 0) {
          HStack(spacing: 8) {
            Text("Profiles")
              .font(.headline)
            Spacer()
            Button(action: { startNewProfile() }) {
              Label("New", systemImage: "plus")
            }
            .buttonStyle(SettingsButton())
          }
          .profilesHeaderPadding()
          .padding(.vertical, 12)
          .overlay(
            Rectangle()
              .frame(height: 1)
              .foregroundColor(.secondary.opacity(0.1)),
            alignment: .bottom
          )

          Form {
            Section {
              ForEach(service.profiles, id: \.id) { p in
                Button(action: { startEditing(profile: p) }) {
                  HStack(spacing: 10) {
                    ProfileListIconView(iconName: p.iconName, colorToken: nil)
                      .opacity(p.isEnabled ? 1 : 0.4)

                    HStack(spacing: 6) {
                      Text(p.title)
                        .fontWeight(.medium)
                        .foregroundColor(p.isEnabled ? .primary : .secondary)

                      if p.isDefault {
                        Text("Default")
                          .font(.caption2)
                          .fontWeight(.semibold)
                          .foregroundColor(.accentColor)
                          .padding(.horizontal, 6)
                          .padding(.vertical, 2)
                          .background(Color.accentColor.opacity(0.15))
                          .clipShape(Capsule())
                      }

                      if !p.isEnabled {
                        Text("Disabled")
                          .font(.caption2)
                          .fontWeight(.semibold)
                          .foregroundColor(.secondary)
                          .padding(.horizontal, 6)
                          .padding(.vertical, 2)
                          .background(Color.secondary.opacity(0.12))
                          .clipShape(Capsule())
                      }

                      if p.postProcessingEnabled {
                        HStack(spacing: 2) {
                          Image(systemName: "wand.and.sparkles")
                          Text("AI")
                        }
                        .font(.caption2)
                        .fontWeight(.semibold)
                        .foregroundColor(.purple)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.purple.opacity(0.15))
                        .clipShape(Capsule())
                      }
                    }
                    Spacer()
                    if let sc = p.shortcut, !sc.isEmpty {
                      let formattedShortcut = ShortcutRecorderView.displayText(for: sc)
                      Text("\(formattedShortcut) · start/stop").font(.caption).foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.secondary.opacity(0.1))
                        .cornerRadius(4)
                        .opacity(p.isEnabled ? 1 : 0.5)
                    }
                  }
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contextMenu {
                  Button("Set Default") { Task { try? await service.setDefault(p.id) } }
                    .disabled(!p.isEnabled)
                  Button("Duplicate") { duplicateProfile(p) }
                  if p.isEnabled {
                    Button("Disable") { setEnabled(p, false) }
                  } else {
                    Button("Enable") { setEnabled(p, true) }
                  }
                  Divider()
                  Button("Delete", role: .destructive) { deleteProfile(p) }
                }
              }
            } header: {
              Text("Profiles")
            } footer: {
              VStack(alignment: .leading, spacing: 6) {
                Text(
                  "Each profile can have its own model, cleanup prompt, and shortcut. Press fn to record with the active profile, or switch profiles while recording."
                )
                .font(.caption)
                .foregroundColor(.secondary)

                if let onOpenShortcuts {
                  Button("Configure Shortcuts…", action: onOpenShortcuts)
                    .buttonStyle(.link)
                    .font(.caption)
                }
              }
              .padding(.top, 2)
            }

            Section {
              VStack(spacing: 12) {
                HStack(spacing: 12) {
                  VStack(alignment: .leading, spacing: 4) {
                    Text("Reset to Defaults")
                      .font(.headline)
                      .foregroundColor(.primary)

                    Text("Replace all profiles with defaults.")
                      .font(.caption)
                      .foregroundColor(.secondary)
                  }

                  Spacer()

                  Button(action: {
                    isShowingResetConfirmation = true
                  }) {
                    if isResettingProfiles {
                      HStack(spacing: 6) {
                        ProgressView()
                          .scaleEffect(0.8)
                        Text("Resetting...")
                      }
                    } else {
                      Text("Reset")
                    }
                  }
                  .buttonStyle(SettingsButton())
                  .disabled(service.profiles.isEmpty || isResettingProfiles)
                }
              }
              .padding(.vertical, 8)
            }

            if let error = errorMessage {
              Section { Text(error).font(.caption).foregroundColor(.red) }
            }
          }
          .formStyle(.grouped)
          .settingsPanePadding()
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
      }

      Spacer()
    }
    .task {
      // Ensure we have the latest data when this view appears
      await service.load()
    }
  }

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

    draft = Profile(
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
    originalProfile = nil
    isNewDraft = true
  }

  private func startEditing(profile: Profile) {
    draft = profile
    draft?.iconColor = nil
    originalProfile = profile
    isNewDraft = false
  }

  private func cancelEditing() {
    draft = nil
    originalProfile = nil
    isNewDraft = false
    errorMessage = nil
  }

  private func saveDraft() {
    guard var current = draft else { return }
    current.iconColor = nil
    draft = current
    Task {
      do {
        if isNewDraft {
          try await service.create(from: current)
        } else {
          try await service.update(profile: current)
        }
        cancelEditing()
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  private func bindingForDraft() -> Binding<Profile>? {
    guard draft != nil else { return nil }
    return Binding(
      get: { draft! },
      set: { v in
        draft = v
        draft?.updatedAt = Date()
      }
    )
  }

  private func duplicateProfile(_ p: Profile) {
    Task {
      do {
        var copy = p
        copy.title = p.title + " Copy"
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

  private func deleteProfile(_ p: Profile) {
    Task {
      do { try await service.remove(id: p.id) } catch { errorMessage = error.localizedDescription }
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

/// One profile being edited: a header with its name, icon and shortcut, then its settings.
struct ProfileDetailView: View {
  @Binding var profile: Profile
  let isNewDraft: Bool
  var errorMessage: String?
  let onBack: () -> Void
  let onSave: () -> Void
  let onDuplicate: () -> Void
  let onDelete: () -> Void
  @State private var isHoveringBackButton = false
  @State private var isConfirmingDelete = false
  private let backButtonSide: CGFloat = 28

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 8) {
        Button(action: onBack) {
          Image(systemName: "chevron.left")
            .foregroundColor(isHoveringBackButton ? .primary : .secondary)
            .padding(6)
            .background(
              RoundedRectangle(cornerRadius: 6)
                .fill(isHoveringBackButton ? Color.gray.opacity(0.15) : Color.clear)
            )
        }
        .frame(width: backButtonSide, height: backButtonSide)
        .buttonStyle(.plain)
        .accessibilityLabel("Back to profiles")
        .onHover { hovering in
          isHoveringBackButton = hovering
        }

        IconPickerView(iconName: $profile.iconName, colorToken: nil, compact: true)

        TextField("Title", text: $profile.title)
          .textFieldStyle(.plain)
          .font(.headline)
          .accessibilityLabel("Profile title")

        ShortcutRecorderView(shortcut: $profile.shortcut)
          .frame(width: 150)
          .help("Recording shortcut")

        Menu {
          Toggle("Default Profile", isOn: $profile.isDefault)
            .disabled(!profile.isEnabled)
          Toggle("Enabled", isOn: $profile.isEnabled)
          if !isNewDraft {
            Divider()
            Button("Duplicate", action: onDuplicate)
            Button("Delete…", role: .destructive) { isConfirmingDelete = true }
          }
        } label: {
          Image(systemName: "ellipsis.circle")
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("More options")

        Button("Save", action: onSave)
          .buttonStyle(SettingsButton())
          .settingsButtonStyle(.primary)
          .keyboardShortcut(.defaultAction)
      }
      .profilesHeaderPadding()
      .padding(.vertical, 12)
      .overlay(
        Rectangle()
          .frame(height: 1)
          .foregroundColor(.secondary.opacity(0.1)),
        alignment: .bottom
      )

      ProfileEditor(profile: $profile, isNewDraft: isNewDraft)
        .settingsPanePadding()

      if let errorMessage {
        Text(errorMessage).font(.caption).foregroundColor(.red)
          .profilesHeaderPadding()
      }
    }
    .onChange(of: profile.isEnabled) { _, enabled in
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
}

/// A profile's settings, one line per section. Each line shows what the section is set to and
/// opens in place, so the whole profile fits the window.
private struct ProfileEditor: View {
  @Binding var profile: Profile
  let isNewDraft: Bool
  @ObservedObject private var settings = SettingsManager.shared
  @ObservedObject private var tuner = PromptTuner.shared
  @State private var expanded: ProfileEditorSection?
  @State private var latestRun: PromptTuningRun?

  private let postProcessingOptions = PostProcessingModelOption.allOptions

  init(profile: Binding<Profile>, isNewDraft: Bool) {
    _profile = profile
    self.isNewDraft = isNewDraft
    // The text is what gets edited most, so its section starts open.
    _expanded = State(initialValue: profile.wrappedValue.mode == .compose ? .writing : .cleanup)
  }

  private var selectedPostProcessingOption: PostProcessingModelOption? {
    postProcessingOptions.first { $0.value == profile.postProcessingModel }
      ?? PostProcessingModelOption.recommendedOption
  }

  private var cleanupSummary: String {
    guard profile.postProcessingEnabled else { return "Off" }
    return selectedPostProcessingOption?.label ?? "On"
  }

  private var tuningSummary: String {
    guard profile.autoTuneEnabled else { return "Off" }
    guard let latestRun, latestRun.isInEffect else { return "Learning from corrections" }
    let date = (latestRun.finishedAt ?? latestRun.startedAt)
      .formatted(.dateTime.day().month(.abbreviated))
    return "Learning · updated \(date)"
  }

  var body: some View {
    Form {
      Section {
        Picker("Mode", selection: $profile.mode) {
          ForEach(ProfileMode.allCases) { mode in
            Text(mode.label).tag(mode)
          }
        }
        .pickerStyle(.segmented)

        // Only asked for once the setting that uses it is on.
        if settings.autoPickProfile {
          TextField(
            "Use when", text: $profile.routingHint,
            prompt: Text("Slack and Messages, short casual replies")
          )
          .autocorrectionDisabled()
        }

        ProfileSectionRow(
          title: "Transcription",
          summary: ProfileTranscriptionRows.summary(for: profile),
          section: .transcription,
          expanded: $expanded
        ) {
          ProfileTranscriptionRows(profile: $profile, settings: settings)
        }

        if profile.mode == .compose {
          ProfileSectionRow(
            title: "Writing",
            summary: ProfileWritingRows.model(settings)?.label ?? "No model",
            section: .writing,
            expanded: $expanded
          ) {
            ProfileWritingRows(profile: $profile, settings: settings)
          }
        } else {
          ProfileSectionRow(
            title: "Clean-up", summary: cleanupSummary, section: .cleanup, expanded: $expanded
          ) {
            cleanupRows
          }

          if profile.postProcessingEnabled && !isNewDraft {
            ProfileSectionRow(
              title: "Prompt tuning", summary: tuningSummary, section: .tuning, expanded: $expanded
            ) {
              ProfileTuningRows(profile: $profile, settings: settings)
            }
          }
        }
      }
    }
    .formStyle(.grouped)
    .task(id: tuner.revision) {
      guard !isNewDraft else { return }
      latestRun = await tuner.runs(profileID: profile.id).first
    }
    .onAppear {
      settings.ensureAPIKeyLoaded()
      profile.iconColor = nil
      useDefaultCleanupModelIfUnknown()
    }
    .onChange(of: profile.mode) { _, mode in
      expanded = mode == .compose ? .writing : .cleanup
    }
    .onChange(of: profile.postProcessingEnabled) { _, enabled in
      if enabled { useDefaultCleanupModelIfUnknown() }
    }
  }

  @ViewBuilder
  private var cleanupRows: some View {
    Toggle("Clean up with AI", isOn: $profile.postProcessingEnabled)

    if profile.postProcessingEnabled {
      Picker("Model", selection: $profile.postProcessingModel) {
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

      ProfileTextEditor(text: $profile.postProcessingPrompt, minHeight: 96)
        .accessibilityLabel("Clean-up prompt")
        .help(
          "Sent as system instructions with the transcript as the user message. Include {{TRANSCRIPTION}} to embed the transcript inline instead."
        )

      Toggle(isOn: $profile.usesScreenContext) {
        Text("Use what is on screen")
        Text("So names and terms are spelt the way they appear there.")
      }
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
  ProfilesSettingsView()
    .frame(width: Constants.Windows.settingsWidth, height: Constants.Windows.settingsHeight)
}

#if DEBUG
  import AppKit
  import SwiftUI

  private struct PreviewWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
      let view = NSView()
      DispatchQueue.main.async { [weak view] in
        guard
          let window = view?.window,
          ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1"
        else { return }

        window.title = "Settings"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        window.level = .floating
        window.setContentSize(
          NSSize(
            width: Constants.Windows.settingsWidth,
            height: Constants.Windows.settingsHeight
          ))
      }
      return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
  }
#endif

private extension View {
  /// Lines the header up with the pane's grouped-form cards, while its rule runs the full width.
  func profilesHeaderPadding() -> some View {
    padding(.leading, 40).padding(.trailing, 20)
  }
}
