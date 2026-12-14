import SwiftUI

/// The parts of the profile editor that open in place. One is open at a time.
enum ProfileEditorSection: Hashable {
  case transcription
  case cleanup
  case tuning
  case writing
}

/// One line of the profile editor: a section's name and what it is set to. Clicking it shows
/// the section's controls as the rows underneath and closes whichever section was open.
struct ProfileSectionRow<Content: View>: View {
  let title: String
  let summary: String
  let section: ProfileEditorSection
  @Binding var expanded: ProfileEditorSection?
  @ViewBuilder var content: () -> Content

  private var isOpen: Bool { expanded == section }

  var body: some View {
    Button {
      withAnimation(.easeInOut(duration: 0.15)) {
        expanded = isOpen ? nil : section
      }
    } label: {
      HStack(spacing: 12) {
        Text(title)
          .fontWeight(.medium)
        Spacer(minLength: 12)
        Text(summary)
          .foregroundColor(.secondary)
          .lineLimit(1)
          .truncationMode(.tail)
        Image(systemName: "chevron.right")
          .font(.caption.weight(.semibold))
          .foregroundColor(.secondary)
          .rotationEffect(.degrees(isOpen ? 90 : 0))
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel(title)
    .accessibilityValue("\(summary), \(isOpen ? "expanded" : "collapsed")")

    if isOpen {
      content()
    }
  }
}

/// Profile editor, Transcription: one list of every model, live or uploaded. A live model also
/// asks where the recording goes when the live text does not arrive.
struct ProfileTranscriptionRows: View {
  @Binding var profile: Profile
  @ObservedObject var settings: SettingsManager

  private var config: LiveTranscriptionConfig? { profile.liveTranscriptionConfig }

  private var uploadModel: ModelOption? {
    TranscriptionData.modelOptions.first { $0.value == profile.transcriptionModel }
  }

  private var choice: Binding<TranscriptionChoice> {
    Binding(
      get: { TranscriptionChoice(profile: profile) },
      set: { $0.apply(to: &profile) })
  }

  /// What the row shows while the section is closed.
  static func summary(for profile: Profile) -> String {
    if let config = profile.liveTranscriptionConfig {
      return "\(config.model.label) · as you speak"
    }
    return TranscriptionData.modelOptions.first { $0.value == profile.transcriptionModel }?.label
      ?? profile.transcriptionModel
  }

  var body: some View {
    Picker("Model", selection: choice) {
      Section("As you speak") {
        ForEach(TranscriptionChoice.liveChoices, id: \.self) { choice in
          if case .live(let model, let route) = choice {
            Text("\(model.label) · \(route.label)").tag(choice)
          }
        }
      }
      Section("After you stop") {
        uploadOptions { TranscriptionChoice.upload($0) }
      }
    }
    .pickerStyle(.menu)

    if let config {
      Picker("If the live text is late, upload to", selection: $profile.transcriptionModel) {
        uploadOptions { $0 }
      }
      .pickerStyle(.menu)

      if settings.liveTranscriptionKey(for: config.route) == nil {
        SettingsWarning(
          "Add your \(config.route == .elevenLabs ? "ElevenLabs" : "OpenRouter") API key in Providers settings. Until then this profile uploads the recording after you stop."
        )
      }
      if let uploadModel {
        MissingKeyNote(provider: uploadModel.provider, settings: settings)
      }

      if config.route == .elevenLabs {
        Toggle(
          isOn: Binding(
            get: { config.nativeEditing },
            set: { on in
              profile.liveTranscription = LiveTranscriptionConfig(
                model: config.model, route: config.route, nativeEditing: on
              ).storageValue
            })
        ) {
          Text("Let ElevenLabs tidy the text")
          Text("Experimental. Replaces clean-up, for a 30% premium.")
        }
        .help(
          "Removes filler words and fixes punctuation in place of clean-up, billed for at least 10 seconds per segment. The text as heard is kept in History."
        )
      }

      SettingsCaption(liveCaption(for: config))
    } else if let uploadModel {
      MissingKeyNote(provider: uploadModel.provider, settings: settings)
      SettingsCaption(Self.facts(for: uploadModel))
        .help(uploadModel.description)
    }
  }

  private func uploadOptions<Tag: Hashable>(tag: @escaping (String) -> Tag) -> some View {
    ForEach(TranscriptionData.modelOptions, id: \.value) { model in
      Text("\(model.label) · \(model.provider.displayName)").tag(tag(model.value))
    }
  }

  static func facts(for model: ModelOption) -> String {
    let cost = String(format: "%.3f", model.costPerHour)
    return
      "\(model.supportedLanguages) · $\(cost) an hour · \(model.realTimeSpeedFactor)× real time · \(model.wordErrorRate) word errors"
  }

  private func liveCaption(for config: LiveTranscriptionConfig) -> String {
    var parts = ["Audio leaves this Mac while you speak, even if you then cancel or say nothing."]
    if config.route == .openRouter {
      parts.append(
        "OpenRouter's realtime API is in alpha and may need preview access. It bills by session time (USD 0.22 an hour listed)."
      )
    }
    if settings.autoPickProfile {
      parts.append(
        "When Echo picks the profile from the screen, the recording is uploaded after you stop instead."
      )
    }
    return parts.joined(separator: " ")
  }
}

/// Profile editor, compose mode: what the writer should keep to.
struct ProfileWritingRows: View {
  @Binding var profile: Profile
  @ObservedObject var settings: SettingsManager

  private var model: AssistantModelOption? { Self.model(settings) }

  static func model(_ settings: SettingsManager) -> AssistantModelOption? {
    AssistantModelOption.resolve(settings.writingModel, keys: settings.providersWithKeys)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text("Instructions")
        .font(.subheadline)
        .fontWeight(.medium)

      ProfileTextEditor(text: $profile.composeInstructions, minHeight: 60)

      SettingsCaption(
        "Optional. Say what you want written, like “tell her Thursday works but push it to three”, and Echo writes it from the window you are in. Add anything it should keep to here, such as a sign-off or how formal to be."
      )
    }

    // The section's own line already names the model.
    if model == nil {
      SettingsWarning(
        "Add an OpenRouter or Groq API key in Providers settings to write with this profile.")
    }
  }
}

/// The bordered text box for a profile's prompt or writing instructions.
struct ProfileTextEditor: View {
  @Binding var text: String
  let minHeight: CGFloat

  var body: some View {
    TextEditor(text: $text)
      .textEditorStyle(.plain)
      .font(.body)
      .frame(minHeight: minHeight)
      .scrollIndicators(.never)
      .padding(10)
      .background(.background)
      .clipShape(RoundedRectangle(cornerRadius: 6))
      .overlay(
        RoundedRectangle(cornerRadius: 6)
          .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
      )
  }
}

/// Profile editor, Prompt tuning: lets Echo improve the clean-up prompt from the user's
/// corrections, shows what the last attempt did, and offers the same review to a coding agent.
struct ProfileTuningRows: View {
  @Binding var profile: Profile
  @ObservedObject var settings: SettingsManager
  @ObservedObject private var tuner = PromptTuner.shared
  @ObservedObject private var profilesService = ProfilesService.shared
  @State private var runs: [PromptTuningRun] = []
  @State private var errorMessage: String?
  @State private var copiedReviewPrompt = false
  @State private var copyFeedbackTask: Task<Void, Never>?

  private var isRunning: Bool { tuner.runningProfileIDs.contains(profile.id) }
  private var latest: PromptTuningRun? { runs.first }

  /// Tuning reads and rewrites the saved prompt, so edits still in the editor come first.
  private var hasUnsavedPrompt: Bool {
    profilesService.profiles.first { $0.id == profile.id }?.postProcessingPrompt
      != profile.postProcessingPrompt
  }

  var body: some View {
    Toggle("Learn from my corrections", isOn: $profile.autoTuneEnabled)
      .help(
        "About once a day, Echo rewrites this prompt from the edits you make after pasting. It keeps the new prompt only if it makes fewer errors on dictations it was not written from."
      )
      .task(id: tuner.revision) {
        runs = await tuner.runs(profileID: profile.id)
      }
      .onDisappear { copyFeedbackTask?.cancel() }

    if !settings.enableHistory || !settings.learnFromEdits {
      SettingsWarning(
        settings.enableHistory
          ? "“Learn from my edits” is off in Assistant settings, so there are no corrections to learn from."
          : "History is off, so Echo is not keeping your corrections. Enable it in History settings."
      )
    }

    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text(statusText)
        .font(.caption)
        .foregroundColor(.secondary)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)

      if let latest, latest.isInEffect {
        Button("Undo") { undo(latest) }
          .buttonStyle(.bordered)
          .disabled(isRunning)
      }

      Button(action: tuneNow) {
        // Both labels are laid out, so the button keeps its width while it works.
        ZStack {
          Text("Tune Now").opacity(isRunning ? 0 : 1)
          ProgressView().controlSize(.small).opacity(isRunning ? 1 : 0)
        }
      }
      .buttonStyle(.bordered)
      .disabled(isRunning || hasUnsavedPrompt)
      .help(hasUnsavedPrompt ? "Save your changes to the prompt first" : "")
    }

    if let errorMessage {
      Text(errorMessage)
        .font(.caption)
        .foregroundColor(.red)
    }

    HStack(alignment: .firstTextBaseline, spacing: 12) {
      Text("Or have a coding agent review this profile's history.")
        .font(.caption)
        .foregroundColor(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)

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
      .help(
        "Paste into a coding agent (like Claude Code or Codex) to review this profile's dictation history, spot misheard terms, and suggest an improved prompt and vocabulary list."
      )
    }
  }

  private var statusText: String {
    if isRunning { return "Testing a new prompt against your recent dictations." }
    guard let latest else { return "Not tuned yet." }
    return Self.describe(latest)
  }

  /// One run in a sentence or two.
  static func describe(_ run: PromptTuningRun) -> String {
    let date = (run.finishedAt ?? run.startedAt).formatted(date: .abbreviated, time: .omitted)
    switch run.outcome {
    case .applied:
      let rates = String(
        format: "Word errors fell from %.1f%% to %.1f%%.", run.baselineRate * 100,
        run.candidateRate * 100)
      let summary = run.summary.map { " \($0)" } ?? ""
      return run.revertedAt == nil
        ? "Updated \(date). \(rates)\(summary)" : "Updated \(date), then undone."
    case .rejected:
      return "Tried \(date). \(run.message ?? "The new prompt did not do better.") Nothing changed."
    case .skipped:
      return run.message ?? "Nothing to learn from yet."
    case .failed:
      return "Could not run on \(date): \(run.message ?? "unknown error")"
    }
  }

  private func tuneNow() {
    errorMessage = nil
    Task {
      guard let run = await tuner.tune(profileID: profile.id) else { return }
      // The saved prompt changed underneath the editor. Show it, or Save would undo it.
      if run.outcome == .applied, let prompt = run.newPrompt {
        profile.postProcessingPrompt = prompt
      }
    }
  }

  private func undo(_ run: PromptTuningRun) {
    errorMessage = nil
    Task {
      do {
        try await tuner.revert(run)
        profile.postProcessingPrompt = run.oldPrompt
      } catch {
        errorMessage = error.localizedDescription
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
}
