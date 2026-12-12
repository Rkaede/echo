import SwiftUI

/// Profile editor: whether the profile pastes what is said or writes from it.
struct ProfileModeSection: View {
  @Binding var profile: Profile
  @ObservedObject var settings: SettingsManager

  var body: some View {
    Section {
      Picker("Mode", selection: $profile.mode) {
        ForEach(ProfileMode.allCases) { mode in
          Text(mode.label).tag(mode)
        }
      }
      .pickerStyle(.segmented)

      SettingsCaption(
        profile.mode == .compose
          ? "Say what you want written, like “tell her Thursday works but push it to three”. Echo reads the window you are in and writes it for you."
          : "Pastes what you say."
      )

      // Only asked for once the setting that uses it is on.
      if settings.autoPickProfile {
        TextField(
          "Use when", text: $profile.routingHint,
          prompt: Text("Slack and Messages, short casual replies")
        )
        .autocorrectionDisabled()
      }
    }
  }
}

/// Profile editor, compose mode: what the writer should keep to.
struct ProfileWritingSection: View {
  @Binding var profile: Profile
  @ObservedObject var settings: SettingsManager

  private var model: AssistantModelOption? {
    AssistantModelOption.resolve(settings.writingModel, keys: settings.providersWithKeys)
  }

  var body: some View {
    Section("Writing") {
      VStack(alignment: .leading, spacing: 8) {
        Text("Instructions")
          .font(.subheadline)
          .fontWeight(.medium)

        TextEditor(text: $profile.composeInstructions)
          .textEditorStyle(.plain)
          .font(.body)
          .frame(minHeight: 60)
          .scrollIndicators(.never)
          .padding(10)
          .background(.background)
          .clipShape(RoundedRectangle(cornerRadius: 6))
          .overlay(
            RoundedRectangle(cornerRadius: 6)
              .stroke(Color.secondary.opacity(0.3), lineWidth: 1)
          )

        SettingsCaption(
          "Optional. Anything Echo should keep to when it writes with this profile, such as a sign-off or how formal to be."
        )
      }

      if let model {
        LabeledContent("Model", value: model.label)
      } else {
        SettingsWarning(
          "Add an OpenRouter or Groq API key in Providers settings to write with this profile.")
      }
    }
  }
}

/// Profile editor: lets Echo improve the clean-up prompt from the user's corrections, and
/// shows what the last attempt did.
struct ProfileTuningSection: View {
  @Binding var profile: Profile
  @ObservedObject var settings: SettingsManager
  @ObservedObject private var tuner = PromptTuner.shared
  @ObservedObject private var profilesService = ProfilesService.shared
  @State private var runs: [PromptTuningRun] = []
  @State private var errorMessage: String?

  private var isRunning: Bool { tuner.runningProfileIDs.contains(profile.id) }
  private var latest: PromptTuningRun? { runs.first }

  /// Tuning reads and rewrites the saved prompt, so edits still in the editor come first.
  private var hasUnsavedPrompt: Bool {
    profilesService.profiles.first { $0.id == profile.id }?.postProcessingPrompt
      != profile.postProcessingPrompt
  }

  var body: some View {
    Section {
      Toggle("Learn from my corrections", isOn: $profile.autoTuneEnabled)

      SettingsCaption(
        "About once a day, Echo rewrites this prompt from the edits you make after pasting. It keeps the new prompt only if it makes fewer errors on dictations it was not written from."
      )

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
    }
    .task(id: tuner.revision) {
      runs = await tuner.runs(profileID: profile.id)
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
}

/// Profile editor: the opt-in live transcription trial. Off by default.
struct ProfileLiveTranscriptionSection: View {
  @Binding var profile: Profile
  @ObservedObject var settings: SettingsManager

  private var config: LiveTranscriptionConfig? { profile.liveTranscriptionConfig }

  private var enabled: Binding<Bool> {
    Binding(
      get: { config != nil },
      set: { on in
        profile.liveTranscription = on
          ? LiveTranscriptionConfig(
            model: .scribeV3Live,
            route: settings.hasElevenLabsAPIKey ? .elevenLabs : .openRouter
          ).storageValue
          : ""
      })
  }

  private func update(_ change: (inout LiveTranscriptionConfig) -> Void) {
    guard var current = config else { return }
    change(&current)
    profile.liveTranscription = LiveTranscriptionConfig(
      model: current.model, route: current.route, nativeEditing: current.nativeEditing
    ).storageValue
  }

  var body: some View {
    Section("Live transcription (trial)") {
      Toggle("Transcribe while I speak", isOn: enabled)
      SettingsCaption(
        "Sends your audio as you speak, so the text is ready sooner when you stop. Audio leaves this Mac during the recording, even if you then cancel it or it turns out to be silence. The recording is still kept on this Mac and uploaded as usual if the live text does not arrive in time."
      )
      if let config {
        Picker(
          "Model",
          selection: Binding(get: { config.model }, set: { model in update { $0.model = model } })
        ) {
          ForEach(LiveTranscriptionModel.allCases) { Text($0.label).tag($0) }
        }
        Picker(
          "Through",
          selection: Binding(get: { config.route }, set: { route in update { $0.route = route } })
        ) {
          ForEach(LiveTranscriptionRoute.allCases) { Text($0.label).tag($0) }
        }
        if settings.liveTranscriptionKey(for: config.route) == nil {
          SettingsWarning(
            config.route == .elevenLabs
              ? "Add your ElevenLabs API key in Providers settings. Until then this profile uploads the recording after you stop."
              : "Add your OpenRouter API key in Providers settings. Until then this profile uploads the recording after you stop."
          )
        }
        if config.route == .openRouter {
          SettingsCaption(
            "OpenRouter's realtime API is in public alpha and may need preview access. Billed by session time (USD 0.22 an hour listed), from the start of the recording until the text arrives."
          )
        }
        if config.route == .elevenLabs {
          Toggle(
            "Let ElevenLabs tidy the text",
            isOn: Binding(
              get: { config.nativeEditing }, set: { on in update { $0.nativeEditing = on } })
          )
          SettingsCaption(
            "Experimental. Removes filler words and fixes punctuation in place of clean-up, for a 30% premium billed for at least 10 seconds per segment. The text as heard is kept in History."
          )
        }
        if profile.liveTranscriptionConfig != nil && settings.autoPickProfile {
          SettingsCaption(
            "When Echo picks the profile from the screen, the recording is uploaded after you stop instead, because the profile is not known while you speak."
          )
        }
      }
    }
  }
}
