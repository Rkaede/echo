import AppKit
import SwiftUI

/// Settings › Assistant: what Echo does beyond typing what was said. It learns from the
/// user's edits, writes in their style, drafts replies, and runs spoken tasks.
struct AssistantSettingsView: View {
  @ObservedObject private var settings = SettingsManager.shared
  @ObservedObject private var profilesService = ProfilesService.shared
  @ObservedObject private var style = WritingStyleService.shared
  @ObservedObject private var historyManager = HistoryManager.shared
  @State private var shortcutError: String?
  @State private var copiedInstallCommand = false
  @State private var hasHandoffScript = AgentTools.hasHandoffScript
  @State private var editCounts = EditCounts()
  @State private var showsCorrections = false

  var onOpenHistorySettings: (() -> Void)?

  var body: some View {
    Form {
      learningSection
      writingSection
      draftsSection
      agentsSection
    }
    .formStyle(.grouped)
    .settingsPanePadding()
    .onAppear {
      settings.ensureAPIKeyLoaded()
      hasHandoffScript = AgentTools.hasHandoffScript
    }
  }

  // MARK: - Learning

  private var learningSection: some View {
    Section("Learning") {
      Toggle("Learn from my edits", isOn: $settings.learnFromEdits)

      SettingsCaption(
        "After inserting text, Echo watches it for a few minutes and keeps your corrected version in History. A profile can use these to improve its clean-up prompt. Password fields are never read."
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

      SettingsActionRow(title: "Corrections", detail: correctionsStatus) {
        Button("View…") { showsCorrections = true }
          .disabled(editCounts.changed == 0)
      }
    }
    // Reads again when a row is saved, so an edit made in another app shows up here.
    .task(id: historyManager.recentTranscriptions) {
      editCounts = await historyManager.editCounts()
    }
    .sheet(isPresented: $showsCorrections) { CorrectionsView() }
  }

  private var correctionsStatus: String {
    guard editCounts.followed > 0 else { return "None yet" }
    return "You changed \(editCounts.changed) of \(editCounts.followed) inserted texts"
  }

  // MARK: - Writing

  private var writingSection: some View {
    Section("Writing") {
      AssistantModelPicker(title: "Model", selection: $settings.writingModel, settings: settings)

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
        "Press the shortcut in a conversation and Echo drafts your reply from what is on screen. Press it again to insert it, say what to change, or press Esc to dismiss. Nothing is ever sent for you."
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
        "Start a dictation with the keyword and the rest is run as a task instead of being typed: “\(keywordExample), find the cheapest direct flight to Lisbon next Friday”. The agent sees the window you were in and notifies you when it is done. Its tasks are listed under Agents in the menu bar."
      )

      Group {
        TextField("Keyword", text: $settings.agentKeyword, prompt: Text(AgentTrigger.defaultKeyword))
          .autocorrectionDisabled()

        if !AgentTrigger.isUsable(settings.agentKeyword) {
          SettingsWarning(
            "Use one to four words with at least four letters, so ordinary dictation cannot set it off."
          )
        }

        AssistantModelPicker(title: "Model", selection: $settings.agentModel, settings: settings)

        Toggle("Search the web", isOn: $settings.agentWebSearch)
        Toggle("Search my dictations", isOn: $settings.agentHistoryAccess)

        TextField(
          "Shortcuts it may run", text: $settings.agentShortcutNames,
          prompt: Text("One name per line"), axis: .vertical
        )
        .lineLimit(1...4)
        .autocorrectionDisabled()

        handoffRows
      }
      .disabled(!settings.agentsEnabled)
    }
  }

  private var keywordExample: String {
    let keyword = settings.agentKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
    return keyword.isEmpty ? AgentTrigger.defaultKeyword : keyword
  }

  /// Where programming tasks go, and the project they are about.
  @ViewBuilder
  private var handoffRows: some View {
    let handoff = settings.agentCodingHandoff

    Picker("Send coding tasks to", selection: $settings.agentCodingHandoff) {
      ForEach(CodingHandoff.allCases) { Text($0.label).tag($0) }
    }
    .pickerStyle(.menu)

    switch handoff {
    case .off: EmptyView()
    case .claude, .codex:
      if handoff.isInstalled {
        SettingsCaption(
          "Ask for work on code and the task opens in \(handoff.label), typed in for you to check and send."
        )
      } else {
        SettingsWarning("\(handoff.label) is not installed on this Mac.")
      }
    case .script: scriptRow
    }

    if handoff != .off {
      SettingsActionRow(title: "Project folder", detail: projectFolder) {
        Button("Choose…", action: chooseProjectFolder)
      }
    }
  }

  private var projectFolder: String {
    let folder = settings.agentWorkingDirectory
    return folder.isEmpty ? "None" : (folder as NSString).abbreviatingWithTildeInPath
  }

  private func chooseProjectFolder() {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.prompt = "Choose"
    if !settings.agentWorkingDirectory.isEmpty {
      panel.directoryURL = URL(
        fileURLWithPath: (settings.agentWorkingDirectory as NSString).expandingTildeInPath)
    }
    guard panel.runModal() == .OK, let folder = panel.url else { return }
    settings.agentWorkingDirectory = folder.path
  }

  private var scriptRow: some View {
    HStack(spacing: 12) {
      Text(
        hasHandoffScript
          ? "Installed. Agents can pass programming tasks to it."
          : "Runs Claude Code in the background and reports back. Paste the command into Terminal to install the script, then edit it to suit."
      )
      .font(.caption)
      .foregroundColor(.secondary)
      .fixedSize(horizontal: false, vertical: true)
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
}

#Preview {
  AssistantSettingsView()
    .frame(width: 620, height: 900)
}
