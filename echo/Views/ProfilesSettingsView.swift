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
  @State private var isHoveringBackButton: Bool = false
  @State private var isResettingProfiles: Bool = false
  @State private var isShowingResetConfirmation: Bool = false
  private let backButtonSide: CGFloat = 28

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let binding = bindingForDraft() {
        // Detail view (draft editor)
        HStack(spacing: 8) {
          Button(action: { cancelEditing() }) {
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
          .onHover { hovering in
            isHoveringBackButton = hovering
          }

          Text(isNewDraft ? "New Profile" : binding.wrappedValue.title)
            .font(.headline)
            .padding(.leading, 4)
          Spacer()

          Button("Save") { saveDraft() }
            .buttonStyle(SettingsButton())
            .settingsButtonStyle(.primary)
            .keyboardShortcut(.defaultAction)
        }
        .profilesHeaderPadding()
        .padding(.bottom, 12)
        .padding(.top, 12)
        .overlay(
          Rectangle()
            .frame(height: 1)
            .foregroundColor(.secondary.opacity(0.1)),
          alignment: .bottom
        )

        ProfileEditor(profile: binding, isNewDraft: isNewDraft)
          .settingsPanePadding()

        if let error = errorMessage {
          Text(error).font(.caption).foregroundColor(.red)
            .profilesHeaderPadding()
        }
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

private struct ProfileEditor: View {
  @Binding var profile: Profile
  let isNewDraft: Bool
  @FocusState private var isPromptFocused: Bool
  @ObservedObject private var settings = SettingsManager.shared
  @State private var copiedReviewPrompt = false
  @State private var copyFeedbackTask: Task<Void, Never>?

  private var selectedModel: ModelOption? {
    TranscriptionData.modelOptions.first { $0.value == profile.transcriptionModel }
  }

  private let postProcessingOptions = PostProcessingModelOption.allOptions

  private var selectedPostProcessingOption: PostProcessingModelOption? {
    postProcessingOptions.first { $0.value == profile.postProcessingModel }
      ?? PostProcessingModelOption.recommendedOption
  }

  var body: some View {
    Form {
      Section("General") {
        TextField(
          "Title",
          text: Binding(
            get: { profile.title },
            set: { v in profile.title = v }
          ))

        LabeledContent("Icon") {
          IconPickerView(
            iconName: Binding(
              get: { profile.iconName },
              set: { newValue in profile.iconName = newValue }
            ),
            colorToken: nil
          )
        }

        Toggle("Enabled", isOn: $profile.isEnabled)

        Toggle("Default", isOn: $profile.isDefault)
          .disabled(!profile.isEnabled)
        HStack {
          Text("Recording shortcut")
          Spacer(minLength: 12)
          ShortcutRecorderView(
            shortcut: Binding(
              get: { profile.shortcut },
              set: { newValue in profile.shortcut = newValue }
            )
          )
          .frame(maxWidth: 150, alignment: .trailing)
        }
      }

      ProfileModeSection(profile: $profile, settings: settings)

      Section("Transcription") {
        Picker("Model", selection: $profile.transcriptionModel) {
          ForEach(TranscriptionData.modelOptions, id: \.value) { model in
            Text("\(model.label) · \(model.provider.displayName)").tag(model.value)
          }
        }
        .pickerStyle(.menu)

        if let model = selectedModel {
          MissingKeyNote(provider: model.provider, settings: settings)
        }

        if let model = selectedModel {
          VStack(alignment: .leading, spacing: 8) {
            Text(model.description)
              .font(.caption)
              .foregroundColor(.secondary)
              .padding(.bottom, 4)

            Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 8) {
              GridRow {
                Text("Languages:")
                  .font(.caption)
                  .fontWeight(.semibold)
                  .gridColumnAlignment(.trailing)
                Text(model.supportedLanguages)
                  .font(.caption)
                  .foregroundColor(.secondary)
                  .gridColumnAlignment(.leading)
              }

              GridRow {
                Text("Cost per Hour:")
                  .font(.caption)
                  .fontWeight(.semibold)
                  .gridColumnAlignment(.trailing)
                Text("$\(String(format: "%.3f", model.costPerHour))")
                  .font(.caption)
                  .foregroundColor(.secondary)
                  .gridColumnAlignment(.leading)
              }

              GridRow {
                Text("Speed Factor:")
                  .font(.caption)
                  .fontWeight(.semibold)
                  .gridColumnAlignment(.trailing)
                Text("\(model.realTimeSpeedFactor)x real-time")
                  .font(.caption)
                  .foregroundColor(.secondary)
                  .gridColumnAlignment(.leading)
              }

              GridRow {
                Text("Word Error Rate:")
                  .font(.caption)
                  .fontWeight(.semibold)
                  .gridColumnAlignment(.trailing)
                Text(model.wordErrorRate)
                  .font(.caption)
                  .foregroundColor(.secondary)
                  .gridColumnAlignment(.leading)
              }
            }
          }
          .padding(.top, 4)
        }
      }

      ProfileLiveTranscriptionSection(profile: $profile, settings: settings)

      if profile.mode == .compose {
        ProfileWritingSection(profile: $profile, settings: settings)
      } else {
        Section {
          HStack {
            Text("Post-Processing")
              .font(.headline)
            if profile.postProcessingEnabled {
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
            Spacer()
          }
          .padding(.bottom, 4)

          Toggle("Enable", isOn: $profile.postProcessingEnabled)

          VStack(alignment: .leading, spacing: 8) {
            Picker("Model", selection: $profile.postProcessingModel) {
              ForEach(postProcessingOptions, id: \.value) { option in
                Text(pickerLabel(for: option))
                  .tag(option.value)
                  .disabled(option.disabled)
              }
            }
            .pickerStyle(.menu)

            if let option = selectedPostProcessingOption {
              Text(option.description)
                .font(.caption)
                .foregroundColor(.secondary)
              if profile.postProcessingEnabled {
                MissingKeyNote(provider: option.provider, settings: settings)
              }
            }
          }

          VStack(alignment: .leading, spacing: 8) {
            Text("Prompt")
              .font(.subheadline)
              .fontWeight(.medium)
              .foregroundColor(profile.postProcessingEnabled ? .primary : .secondary)

            TextEditor(
              text: Binding(
                get: { profile.postProcessingPrompt },
                set: { v in profile.postProcessingPrompt = v }
              )
            )
            .focused($isPromptFocused)
            .textEditorStyle(.plain)
            .font(.body)
            .frame(minHeight: 80)
            .scrollIndicators(.never)
            .padding(10)
            .background(.background)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(
              RoundedRectangle(cornerRadius: 6)
                .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
            )
            .allowsHitTesting(profile.postProcessingEnabled)
            .opacity(profile.postProcessingEnabled ? 1 : 0.55)

            Text(
              "Sent as system instructions with the transcript as the user message. Include {{TRANSCRIPTION}} to embed the transcript inline instead."
            )
            .font(.caption)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .onChange(of: profile.postProcessingEnabled) { _, enabled in
            if !enabled {
              isPromptFocused = false
            } else {
              let trimmed = profile.postProcessingModel.trimmingCharacters(
                in: .whitespacesAndNewlines)
              if trimmed.isEmpty || !postProcessingOptions.contains(where: { $0.value == trimmed }) {
                profile.postProcessingModel = PostProcessingModelOption.defaultOption(
                  hasGroqKey: settings.hasAPIKey,
                  hasOpenRouterKey: settings.hasOpenRouterAPIKey
                ).value
              }
            }
          }

          Toggle("Use what is on screen", isOn: $profile.usesScreenContext)
            .disabled(!profile.postProcessingEnabled)

          Text(
            "Shows the clean-up model the window you are dictating into, so names and terms are spelt the way they appear there."
          )
          .font(.caption)
          .foregroundColor(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 2)
      }

      if profile.mode == .dictate && profile.postProcessingEnabled && !isNewDraft {
        ProfileTuningSection(profile: $profile, settings: settings)

        Section {
          VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 16) {
              VStack(alignment: .leading, spacing: 4) {
                Text("Improve Prompt with an Agent")
                  .font(.headline)
                  .foregroundColor(.primary)

                Text(
                  "Paste into a coding agent (like Claude Code or Codex) to review this profile's dictation history, spot misheard terms, and suggest an improved prompt and vocabulary list."
                )
                .font(.caption)
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
              }

              Spacer(minLength: 8)

              Button(action: copyCleanupReviewPrompt) {
                ZStack {
                  Label("Copy Instructions", systemImage: "doc.on.clipboard")
                    .opacity(copiedReviewPrompt ? 0 : 1)
                  Label("Copied", systemImage: "checkmark")
                    .opacity(copiedReviewPrompt ? 1 : 0)
                }
                .animation(.easeInOut(duration: 0.15), value: copiedReviewPrompt)
              }
              .buttonStyle(.bordered)
              .fixedSize()
              .accessibilityLabel(copiedReviewPrompt ? "Copied" : "Copy Instructions")
            }

            if !settings.enableHistory {
              Label(
                "History is off, so Echo isn't saving dictations to review. Enable it in History settings.",
                systemImage: "exclamationmark.triangle.fill"
              )
              .font(.caption)
              .foregroundColor(.orange)
            }
          }
          .padding(.vertical, 4)
        }
      }
    }
    .formStyle(.grouped)
    .onAppear {
      settings.ensureAPIKeyLoaded()
      profile.iconColor = nil
      let trimmedModel = profile.postProcessingModel.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmedModel.isEmpty
        || !postProcessingOptions.contains(where: { $0.value == trimmedModel })
      {
        profile.postProcessingModel = PostProcessingModelOption.defaultOption(
          hasGroqKey: settings.hasAPIKey,
          hasOpenRouterKey: settings.hasOpenRouterAPIKey
        ).value
      }
    }
    .onDisappear {
      copyFeedbackTask?.cancel()
    }
    .onChange(of: profile.isEnabled) { _, newValue in
      if !newValue {
        profile.isDefault = false
      }
    }
  }

  private func copyCleanupReviewPrompt() {
    let profile = profile
    copyFeedbackTask?.cancel()
    copyFeedbackTask = Task {
      let text = CleanupReviewPrompt.make(
        profileTitle: profile.title,
        profileID: profile.id,
        prompt: profile.postProcessingPrompt,
        model: PostProcessingModelOption.resolve(profile.postProcessingModel),
        databasePath: await DatabaseService.shared.databasePath()
      )
      guard !Task.isCancelled else { return }
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(text, forType: .string)
      copiedReviewPrompt = true
      try? await Task.sleep(for: .seconds(2))
      guard !Task.isCancelled else { return }
      copiedReviewPrompt = false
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
private struct MissingKeyNote: View {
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
