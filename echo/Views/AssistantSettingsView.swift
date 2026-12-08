import AppKit
import SwiftUI

/// Settings › Assistant: what Echo does beyond typing what was said. It learns from the
/// user's edits, writes in their style, drafts replies, and runs spoken tasks.
struct AssistantSettingsView: View {
  @ObservedObject private var settings = SettingsManager.shared
  @ObservedObject private var profilesService = ProfilesService.shared
  @ObservedObject private var style = WritingStyleService.shared
  @State private var shortcutError: String?
  @State private var copiedInstallCommand = false
  @State private var hasHandoffScript = AgentTools.hasHandoffScript
  @State private var canCaptureScreen = ScreenshotService.hasScreenCapturePermission

  var onOpenHistorySettings: (() -> Void)?

  var body: some View {
    Form {
      learningSection
      writingSection
      draftsSection
      agentsSection
      screenSection
    }
    .formStyle(.grouped)
    .settingsPanePadding()
    .onAppear {
      settings.ensureAPIKeyLoaded()
      hasHandoffScript = AgentTools.hasHandoffScript
      canCaptureScreen = ScreenshotService.hasScreenCapturePermission
    }
  }

  // MARK: - Learning

  private var learningSection: some View {
    Section("Learning") {
      Toggle("Learn from my edits", isOn: $settings.learnFromEdits)

      SettingsCaption(
        "After pasting, Echo watches that text for a few minutes and keeps your corrected version in History. A profile can use these to improve its clean-up prompt. Password fields are never read."
      )

      if !settings.enableHistory {
        HStack(alignment: .firstTextBaseline) {
          SettingsWarning("History is off, so there is nothing to learn from.")
          Spacer(minLength: 12)
          if let onOpenHistorySettings {
            Button("History Settings…", action: onOpenHistorySettings)
              .buttonStyle(.link)
              .font(.caption)
          }
        }
      }
    }
  }

  // MARK: - Writing

  private var writingSection: some View {
    Section("Writing") {
      modelPicker("Model", selection: $settings.writingModel)

      Toggle("Write in my style", isOn: $settings.useWritingStyle)

      if settings.useWritingStyle {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
          Text(styleStatus)
            .font(.caption)
            .foregroundColor(style.lastError == nil ? .secondary : .orange)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)

          if style.style != nil {
            Button("Forget") { style.clear() }
              .buttonStyle(.bordered)
              .disabled(style.isRefreshing)
          }

          Button {
            Task { await style.refresh() }
          } label: {
            ZStack {
              Text(style.style == nil ? "Learn Now" : "Refresh").opacity(style.isRefreshing ? 0 : 1)
              ProgressView().controlSize(.small).opacity(style.isRefreshing ? 1 : 0)
            }
          }
          .buttonStyle(.bordered)
          .disabled(style.isRefreshing || !settings.enableHistory)
        }
      }

      Toggle("Pick the profile from the screen", isOn: $settings.autoPickProfile)

      SettingsCaption(
        "fn chooses the profile from the app and window you are in. Say when to use each profile in its “Use when” field."
      )
    }
  }

  private var styleStatus: String {
    if let error = style.lastError { return error }
    if style.isRefreshing { return "Reading your recent dictations." }
    guard let learned = style.style else {
      return settings.enableHistory
        ? "Not learned yet. Learning sends recent dictations to the most capable model you have a key for."
        : "Needs History to be on."
    }
    let when = learned.updatedAt.formatted(.relative(presentation: .named))
    return "Learned from \(learned.sampleCount) dictations, \(when)."
  }

  // MARK: - Drafts

  private var draftsSection: some View {
    Section("Drafts") {
      Toggle("Draft replies", isOn: draftsEnabledBinding)

      SettingsCaption(
        "Press the shortcut in a conversation and Echo drafts your reply from what is on screen. Press it again to paste, say what to change, or press Esc to dismiss. Nothing is ever sent for you."
      )

      LabeledContent("Shortcut") {
        ShortcutRecorderView(shortcut: draftShortcutBinding)
          .frame(width: 220)
      }
      .disabled(!settings.draftsEnabled)

      if let shortcutError {
        Text(shortcutError)
          .font(.caption)
          .foregroundColor(.red)
      }
    }
  }

  private var draftsEnabledBinding: Binding<Bool> {
    Binding(
      get: { settings.draftsEnabled },
      set: { enabled in
        shortcutError = nil
        // A shortcut another action took while drafts were off is cleared, not shared.
        if enabled, !isFree(settings.draftShortcut) {
          settings.draftShortcut = ""
          shortcutError = "The draft shortcut is used elsewhere. Choose another."
        }
        settings.draftsEnabled = enabled
        GlobalShortcutMonitor.shared.loadDraftShortcut(settings.activeDraftShortcut)
      }
    )
  }

  private var draftShortcutBinding: Binding<String?> {
    Binding(
      get: { settings.draftShortcut.isEmpty ? nil : settings.draftShortcut },
      set: { newValue in
        let normalized = newValue.flatMap { $0.isEmpty ? nil : ShortcutUtils.normalize($0) }
        do {
          try ShortcutUtils.validate(normalized, against: otherShortcuts)
          settings.draftShortcut = normalized ?? ""
          GlobalShortcutMonitor.shared.loadDraftShortcut(settings.activeDraftShortcut)
          shortcutError = nil
        } catch {
          shortcutError = error.localizedDescription
        }
      }
    )
  }

  private var otherShortcuts: [String?] {
    profilesService.profiles.map(\.shortcut) + [
      settings.notesModeShortcut, settings.previousProfileShortcut, settings.nextProfileShortcut,
    ]
  }

  private func isFree(_ shortcut: String) -> Bool {
    (try? ShortcutUtils.validate(shortcut, against: otherShortcuts)) != nil
  }

  // MARK: - Agents

  private var agentsSection: some View {
    Section("Agents") {
      Toggle(
        "Run spoken tasks",
        isOn: Binding(
          get: { settings.agentsEnabled },
          set: { enabled in
            settings.agentsEnabled = enabled
            // Results arrive as notifications, so ask when the feature is first turned on.
            if enabled { AssistantNotifier.shared.requestPermission() }
          }
        ))

      SettingsCaption(
        "Start a dictation with the keyword and the rest is run as a task instead of being pasted: “\(keywordExample), find the cheapest direct flight to Lisbon next Friday”. The agent sees the window you were in and notifies you when it is done. Its tasks are listed under Agents in the menu bar."
      )

      Group {
        TextField("Keyword", text: $settings.agentKeyword, prompt: Text(AgentTrigger.defaultKeyword))
          .autocorrectionDisabled()

        if !AgentTrigger.isUsable(settings.agentKeyword) {
          SettingsWarning(
            "Use one to four words with at least four letters, so ordinary dictation cannot set it off."
          )
        }

        modelPicker("Model", selection: $settings.agentModel)

        Toggle("Search the web", isOn: $settings.agentWebSearch)
        Toggle("Search my dictations", isOn: $settings.agentHistoryAccess)

        TextField(
          "Shortcuts it may run", text: $settings.agentShortcutNames,
          prompt: Text("One name per line"), axis: .vertical
        )
        .lineLimit(1...4)
        .autocorrectionDisabled()

        handoffRow
      }
      .disabled(!settings.agentsEnabled)
    }
  }

  private var keywordExample: String {
    let keyword = settings.agentKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
    return keyword.isEmpty ? AgentTrigger.defaultKeyword : keyword
  }

  /// Echo is sandboxed, so it cannot run a coding agent itself. It can run a script the user
  /// installs in its scripts folder, which macOS lets only the user write to.
  private var handoffRow: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .firstTextBaseline, spacing: 12) {
        VStack(alignment: .leading, spacing: 2) {
          Text("Coding agent hand-off")
          Text(
            hasHandoffScript
              ? "Installed. Agents can pass programming tasks to it."
              : "Lets agents pass programming tasks to Claude Code. Paste the command into Terminal to install the script, then edit it to suit."
          )
          .font(.caption)
          .foregroundColor(.secondary)
          .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        Button(action: copyInstallCommand) {
          ZStack {
            Text("Copy Install Command").opacity(copiedInstallCommand ? 0 : 1)
            Text("Copied").opacity(copiedInstallCommand ? 1 : 0)
          }
        }
        .buttonStyle(.bordered)
        .fixedSize()
      }

      if hasHandoffScript {
        TextField(
          "Project folder", text: $settings.agentWorkingDirectory,
          prompt: Text("~/code/my-project")
        )
        .autocorrectionDisabled()
      }
    }
  }

  /// A Terminal command that writes the hand-off script. The script gets the task as its
  /// first argument and the project folder as its second, and starts Claude Code through
  /// the user's login shell so `claude` is found on their PATH.
  static var handoffInstallCommand: String {
    let folder =
      AgentTools.handoffScriptURL?.deletingLastPathComponent().path
      ?? "~/Library/Application Scripts/\(Bundle.main.bundleIdentifier ?? "io.littlecove.echo")"
    return """
      mkdir -p "\(folder)" && cat > "\(folder)/\(AgentTools.handoffScriptName)" <<'EOF'
      #!/bin/sh
      # Echo runs this with the task as $1 and your project folder as $2.
      folder="$2"
      case "$folder" in "~"*) folder="$HOME${folder#\\~}" ;; esac
      cd "${folder:-$HOME}" || exit 1
      ECHO_TASK="$1" exec "${SHELL:-/bin/zsh}" -lc 'claude -p "$ECHO_TASK"'
      EOF
      chmod +x "\(folder)/\(AgentTools.handoffScriptName)"
      """
  }

  private func copyInstallCommand() {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(Self.handoffInstallCommand, forType: .string)
    copiedInstallCommand = true
    Task {
      try? await Task.sleep(for: .seconds(2))
      copiedInstallCommand = false
      hasHandoffScript = AgentTools.hasHandoffScript
    }
  }

  // MARK: - Screen

  private var screenSection: some View {
    Section("Reading the Screen") {
      LabeledContent("Screen Recording") {
        if canCaptureScreen {
          Text("Allowed").foregroundColor(.secondary)
        } else {
          Button("Allow…") {
            _ = ScreenshotService.requestPermissionIfNeeded()
            canCaptureScreen = ScreenshotService.hasScreenCapturePermission
          }
          .buttonStyle(.bordered)
        }
      }

      SettingsCaption(
        "Echo reads the window you are in through Accessibility, and only when a feature above needs it. Some apps expose no text that way. With Screen Recording allowed, Echo reads those from a capture of the window, on this Mac, and keeps no image. Password managers and password fields are skipped."
      )
    }
  }

  // MARK: - Shared pieces

  /// A model menu, with a warning under it when no saved key reaches the chosen model. Each
  /// model is labelled with the provider it will be called through: Claude uses an Anthropic
  /// key when there is one, otherwise OpenRouter.
  @ViewBuilder
  private func modelPicker(_ title: String, selection: Binding<String>) -> some View {
    let keys = settings.providersWithKeys
    Picker(title, selection: selection) {
      ForEach(AssistantModelOption.allOptions) { option in
        let provider = (AssistantModelOption.route(option.value, keys: keys) ?? option).provider
        Text("\(option.label) · \(provider.displayName)").tag(option.value)
      }
    }
    .pickerStyle(.menu)

    let providers = AssistantModelOption.providers(for: selection.wrappedValue)
    if !providers.isEmpty, AssistantModelOption.route(selection.wrappedValue, keys: keys) == nil {
      SettingsWarning(
        "Add your \(providers.map(\.displayName).formatted(.list(type: .or))) API key in Providers settings to use this model."
      )
    }
  }
}

#Preview {
  AssistantSettingsView()
    .frame(width: 620, height: 900)
}
