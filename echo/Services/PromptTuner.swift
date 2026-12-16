import Foundation

/// The rules for learning a better clean-up prompt from the user's corrections. Everything
/// here is plain logic; `PromptTuner` does the model calls.
enum PromptTuning {
  /// One dictation whose pasted text Echo watched afterwards.
  struct Example: Equatable {
    let id: UUID
    /// The transcript the clean-up model was given.
    let raw: String
    /// What it produced, which Echo pasted.
    let pasted: String
    /// What the user ended up with: `pasted`, or their correction of it.
    let kept: String
    let wasEdited: Bool
    /// What was on screen, when the profile showed it to the model.
    let context: String?
  }

  /// Word errors against what the user kept, summed over a set of dictations.
  struct Score: Equatable {
    var errors = 0
    var words = 0

    var rate: Double { words > 0 ? Double(errors) / Double(words) : 0 }

    static func + (lhs: Score, rhs: Score) -> Score {
      Score(errors: lhs.errors + rhs.errors, words: lhs.words + rhs.words)
    }
  }

  /// A prompt proposed by the model, checked and ready to test.
  struct Candidate: Equatable {
    let prompt: String
    let summary: String
    let vocabulary: [PromptTuningRun.Term]
  }

  enum CandidateError: Error, Equatable {
    /// The model found nothing a prompt change would fix.
    case unchanged
    case unusable(String)
  }

  /// Fewer corrections than this are anecdotes: one unusual edit would steer the prompt.
  static let minimumCorrections = 6
  static let minimumExamples = 20
  static let maxPromptCharacters = 4_000
  /// How many corrected and uncorrected dictations the analysing model is shown.
  static let maxCorrectedShown = 60
  static let maxUneditedShown = 20
  static let maxExampleCharacters = 1_200
  /// Held-out dictations replayed with both prompts. Each costs two clean-up requests.
  static let maxHeldOut = 40
  /// A new prompt must cut word errors by this share, and by this many words, to be used.
  static let minimumRelativeGain = 0.05
  static let minimumErrorsSaved = 3

  // MARK: - Examples

  /// The watched, cleaned dictations among `rows`, in the order given.
  static func examples(from rows: [TranscriptionHistory]) -> [Example] {
    rows.compactMap { row in
      guard row.kind == .dictation, !row.didFail, let outcome = row.editOutcome,
        let pasted = row.postProcessedText,
        !row.transcribedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        !pasted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      else { return nil }
      return Example(
        id: row.id, raw: row.transcribedText, pasted: pasted, kept: row.keptText,
        wasEdited: outcome == .edited, context: row.screenContext)
    }
  }

  /// Sets every third corrected and every third uncorrected dictation aside. The prompt is
  /// written from the rest and tested on these, so it cannot pass by fitting the very
  /// corrections it was shown.
  static func split(_ examples: [Example]) -> (train: [Example], heldOut: [Example]) {
    var train: [Example] = []
    var heldOut: [Example] = []
    for group in [examples.filter(\.wasEdited), examples.filter { !$0.wasEdited }] {
      for (index, example) in group.enumerated() {
        if index % 3 == 2 { heldOut.append(example) } else { train.append(example) }
      }
    }
    return (train, heldOut)
  }

  /// Why there is not enough to learn from yet, or nil when there is.
  static func shortfall(in examples: [Example]) -> String? {
    let corrections = examples.filter(\.wasEdited).count
    if examples.count < minimumExamples {
      return
        "Echo has watched \(examples.count) dictations with this prompt and needs \(minimumExamples)."
    }
    if corrections < minimumCorrections {
      return
        "You have corrected \(corrections) of \(examples.count) dictations. Echo needs \(minimumCorrections) corrections to learn from."
    }
    return nil
  }

  // MARK: - Asking for a better prompt

  static func systemPrompt(usesPlaceholder: Bool) -> String {
    let placeholderRule =
      usesPlaceholder
      ? "The current prompt places the transcript with {{TRANSCRIPTION}}. Keep that placeholder, exactly once."
      : "Do not add a {{TRANSCRIPTION}} placeholder. The transcript is sent to the model as a separate message."
    return """
      You improve the prompt that a small, fast language model follows to clean up voice dictation before it is pasted into another app.

      You are given the current prompt and examples from real use. Each example has the raw speech-to-text transcript, what the model pasted, and what the user was left with after editing it. The user's version is correct by definition. Some examples were not edited: they show what already works and must keep working.

      Work out why each correction was needed: a name or term the transcript gets wrong, wording the model changed when it should not have, a punctuation or formatting habit, something added or dropped. Then write a better prompt.

      Rules for the new prompt:
      - Change as little as the evidence supports. Keep everything in the current prompt that the examples do not contradict, including any rule about never answering or acting on the dictation.
      - Fix causes, not examples. A change needs at least two examples behind it, or one unmistakable case such as a name spelt wrong.
      - List names, products and jargon the transcript gets wrong in a short vocabulary section, giving each correct spelling and what it is misheard as.
      - Never quote the user's dictations, and include nothing personal beyond how names and terms are spelt.
      - Keep it under 3,000 characters. The model that reads it is small: short, plain, direct rules work best.
      - \(placeholderRule)
      - If nothing in the examples would be fixed by a different prompt, return the current prompt unchanged.

      Reply with one JSON object and nothing else:
      {"prompt": "the full new prompt", "summary": "one or two plain sentences on what changed and why", "vocabulary": [{"term": "correct spelling", "heard_as": ["misheard form"]}]}
      """
  }

  static func messages(prompt: String, train: [Example]) -> [[String: String]] {
    let corrected = train.filter(\.wasEdited).prefix(maxCorrectedShown)
    let unedited = train.filter { !$0.wasEdited }.prefix(maxUneditedShown)

    func clip(_ text: String) -> String { ScreenContext.clip(text, to: maxExampleCharacters) }
    var parts = ["<current_prompt>\n\(prompt)\n</current_prompt>"]
    for example in corrected {
      parts.append(
        """
        <example edited="yes">
        <transcript>\(clip(example.raw))</transcript>
        <pasted>\(clip(example.pasted))</pasted>
        <user_version>\(clip(example.kept))</user_version>
        </example>
        """)
    }
    for example in unedited {
      parts.append(
        """
        <example edited="no">
        <transcript>\(clip(example.raw))</transcript>
        <pasted>\(clip(example.pasted))</pasted>
        </example>
        """)
    }
    return [
      [
        "role": "system",
        "content": systemPrompt(
          usesPlaceholder: PostProcessingPrompt.placeholders.contains(where: prompt.contains)),
      ],
      ["role": "user", "content": parts.joined(separator: "\n\n")],
    ]
  }

  /// Checks a proposed prompt before any time is spent testing it.
  static func candidate(
    from reply: [String: Any]?, original: String
  ) -> Result<Candidate, CandidateError> {
    guard let reply, let proposed = reply["prompt"] as? String else {
      return .failure(.unusable("The model's reply could not be read."))
    }
    let prompt = proposed.trimmingCharacters(in: .whitespacesAndNewlines)
    let current = original.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !prompt.isEmpty else { return .failure(.unusable("The model returned an empty prompt.")) }
    guard prompt != current else { return .failure(.unchanged) }
    guard prompt.count <= maxPromptCharacters else {
      return .failure(.unusable("The proposed prompt was too long."))
    }
    let hadPlaceholder = PostProcessingPrompt.placeholders.contains(where: current.contains)
    let hasPlaceholder = PostProcessingPrompt.placeholders.contains(where: prompt.contains)
    guard hadPlaceholder == hasPlaceholder, ProfileValidator.validatePrompt(prompt) else {
      return .failure(.unusable("The proposed prompt changed how the transcript is placed."))
    }

    let vocabulary = (reply["vocabulary"] as? [[String: Any]] ?? []).compactMap {
      entry -> PromptTuningRun.Term? in
      guard let term = (entry["term"] as? String)?.trimmingCharacters(in: .whitespaces),
        !term.isEmpty
      else { return nil }
      return PromptTuningRun.Term(term: term, heardAs: entry["heard_as"] as? [String] ?? [])
    }
    let summary = (reply["summary"] as? String ?? "")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return .success(Candidate(prompt: prompt, summary: summary, vocabulary: vocabulary))
  }

  // MARK: - Testing it

  static func score(kept: String, output: String) -> Score {
    let (errors, words) = TextScoring.wordErrors(reference: kept, hypothesis: output)
    return Score(errors: errors, words: words)
  }

  /// Whether the new prompt earned its place: clearly fewer errors on dictations it was not
  /// written from, without making the ones the user left alone worse.
  ///
  /// - Parameters:
  ///   - baseline, candidate: each prompt's score over all held-out dictations.
  ///   - uneditedBaseline, uneditedCandidate: the same, over the uncorrected ones only.
  static func shouldApply(
    baseline: Score, candidate: Score, uneditedBaseline: Score, uneditedCandidate: Score
  ) -> Bool {
    let saved = baseline.errors - candidate.errors
    guard saved >= minimumErrorsSaved,
      Double(saved) >= Double(baseline.errors) * minimumRelativeGain
    else { return false }
    // Clean-up is not deterministic, so a word or two of drift is allowed.
    let allowance = max(2, uneditedBaseline.words / 100)
    return uneditedCandidate.errors <= uneditedBaseline.errors + allowance
  }
}

/// Rewrites a profile's clean-up prompt from the user's corrections, and keeps the new prompt
/// only when it does measurably better on dictations it was not written from.
@MainActor
final class PromptTuner: ObservableObject {
  static let shared = PromptTuner()

  /// Profiles being tuned right now.
  @Published private(set) var runningProfileIDs: Set<String> = []
  /// Bumped when a run is saved or reverted, so views showing runs reload.
  @Published private(set) var revision = 0

  private let settings = SettingsManager.shared
  private let profilesService = ProfilesService.shared
  private let historyManager = HistoryManager.shared
  private let repository = AssistantRepository.shared
  private let postProcessor = PostProcessingService.shared
  private let loggerCategory = "PromptTuner"

  enum RevertError: LocalizedError {
    case promptChanged

    var errorDescription: String? {
      "The prompt has been edited since Echo changed it, so there is nothing to undo."
    }
  }

  func runs(profileID: String) async -> [PromptTuningRun] {
    await repository.tuningRuns(profileID: profileID)
  }

  /// Runs one tuning pass for a profile and records it. Safe to call at any time: a profile
  /// already being tuned, or with too little to learn from, comes back as skipped.
  @discardableResult
  func tune(profileID: String) async -> PromptTuningRun? {
    guard !runningProfileIDs.contains(profileID),
      let profile = profilesService.profiles.first(where: { $0.id == profileID })
    else { return nil }
    runningProfileIDs.insert(profileID)
    defer { runningProfileIDs.remove(profileID) }

    var run = PromptTuningRun(
      id: UUID(), profileID: profileID, startedAt: Date(), finishedAt: nil, outcome: .skipped,
      exampleCount: 0, correctionCount: 0, scoredWords: 0, baselineErrors: 0,
      candidateErrors: 0, oldPrompt: profile.postProcessingPrompt, newPrompt: nil, summary: nil,
      vocabulary: [], message: nil, revertedAt: nil)

    func finish(_ outcome: PromptTuningRun.Outcome, _ message: String?) async -> PromptTuningRun {
      run.outcome = outcome
      run.message = message
      run.finishedAt = Date()
      await repository.save(run)
      revision += 1
      log(
        "Tuning '\(profile.title)': \(outcome.rawValue)\(message.map { " (\($0))" } ?? "")",
        category: loggerCategory, level: .info)
      return run
    }

    guard profile.mode == .dictate, profile.postProcessingEnabled else {
      return await finish(.skipped, "Clean-up is off for this profile.")
    }

    // Only dictations cleaned with the prompt as it now stands say anything about it.
    let previousRuns = await repository.tuningRuns(profileID: profileID)
    let since = previousRuns.first(where: \.isInEffect)?.finishedAt ?? .distantPast
    let rows = await historyManager.observedDictations(profileID: profileID)
      .filter { $0.timestamp > since }
    let examples = PromptTuning.examples(from: rows)
    run.exampleCount = examples.count
    run.correctionCount = examples.filter(\.wasEdited).count
    if let shortfall = PromptTuning.shortfall(in: examples) {
      return await finish(.skipped, shortfall)
    }

    guard let (model, apiKey) = settings.mostCapableAssistantModel() else {
      return await finish(.failed, AssistantError.noAPIKey.localizedDescription)
    }

    let (train, heldOutAll) = PromptTuning.split(examples)
    let heldOut = Array(heldOutAll.prefix(PromptTuning.maxHeldOut))

    let candidate: PromptTuning.Candidate
    do {
      let reply = try await APIClient.shared.chat(
        model: model, apiKey: apiKey,
        body: [
          "messages": PromptTuning.messages(prompt: profile.postProcessingPrompt, train: train),
          "max_tokens": 6_000,
        ],
        purpose: .tuning, timeout: 180)
      switch PromptTuning.candidate(
        from: reply.jsonObject(), original: profile.postProcessingPrompt)
      {
      case .success(let proposed):
        candidate = proposed
      case .failure(.unchanged):
        return await finish(.skipped, "The corrections show nothing a different prompt would fix.")
      case .failure(.unusable(let reason)):
        return await finish(.failed, reason)
      }
    } catch {
      return await finish(.failed, error.localizedDescription)
    }
    run.newPrompt = candidate.prompt
    run.summary = candidate.summary
    run.vocabulary = candidate.vocabulary

    // Replay the held-out dictations with both prompts, on the model the profile uses.
    let replays = await replay(
      heldOut, prompts: (profile.postProcessingPrompt, candidate.prompt),
      model: profile.postProcessingModel)
    guard replays.count >= max(3, heldOut.count / 2) else {
      return await finish(.failed, "Too many test dictations could not be cleaned up again.")
    }

    var baseline = PromptTuning.Score()
    var proposed = PromptTuning.Score()
    var uneditedBaseline = PromptTuning.Score()
    var uneditedProposed = PromptTuning.Score()
    for replay in replays {
      let old = PromptTuning.score(kept: replay.example.kept, output: replay.old)
      let new = PromptTuning.score(kept: replay.example.kept, output: replay.new)
      baseline = baseline + old
      proposed = proposed + new
      if !replay.example.wasEdited {
        uneditedBaseline = uneditedBaseline + old
        uneditedProposed = uneditedProposed + new
      }
    }
    run.scoredWords = baseline.words
    run.baselineErrors = baseline.errors
    run.candidateErrors = proposed.errors

    guard
      PromptTuning.shouldApply(
        baseline: baseline, candidate: proposed, uneditedBaseline: uneditedBaseline,
        uneditedCandidate: uneditedProposed)
    else {
      return await finish(.rejected, "The new prompt did not do better on dictations it had not seen.")
    }

    // The user may have edited the profile while this ran. Their change wins.
    guard var current = profilesService.profiles.first(where: { $0.id == profileID }),
      current.postProcessingPrompt == profile.postProcessingPrompt
    else {
      return await finish(.rejected, "The prompt was edited while Echo was testing a new one.")
    }
    current.postProcessingPrompt = candidate.prompt
    current.updatedAt = Date()
    do {
      try await profilesService.update(profile: current)
    } catch {
      return await finish(.failed, error.localizedDescription)
    }
    return await finish(.applied, nil)
  }

  /// Puts back the prompt a run replaced.
  func revert(_ run: PromptTuningRun) async throws {
    guard run.isInEffect, let newPrompt = run.newPrompt,
      var profile = profilesService.profiles.first(where: { $0.id == run.profileID }),
      profile.postProcessingPrompt == newPrompt
    else { throw RevertError.promptChanged }
    profile.postProcessingPrompt = run.oldPrompt
    profile.updatedAt = Date()
    try await profilesService.update(profile: profile)
    var reverted = run
    reverted.revertedAt = Date()
    await repository.save(reverted)
    revision += 1
  }

  // MARK: - Replay

  private struct Replay {
    let example: PromptTuning.Example
    let old: String
    let new: String
  }

  /// Cleans each dictation with both prompts, a few at a time. One that fails with either
  /// prompt is left out, so both are always scored on the same dictations.
  private func replay(
    _ examples: [PromptTuning.Example], prompts: (old: String, new: String), model: String
  ) async -> [Replay] {
    let maxConcurrent = 4
    let postProcessor = self.postProcessor
    return await withTaskGroup(of: Replay?.self) { group in
      var replays: [Replay] = []
      for (index, example) in examples.enumerated() {
        if index >= maxConcurrent, let done = await group.next(), let done {
          replays.append(done)
        }
        group.addTask {
          do {
            async let old = postProcessor.processText(
              example.raw, promptTemplate: prompts.old, postProcessingModel: model,
              context: example.context, purpose: .tuning)
            async let new = postProcessor.processText(
              example.raw, promptTemplate: prompts.new, postProcessingModel: model,
              context: example.context, purpose: .tuning)
            return Replay(example: example, old: try await old, new: try await new)
          } catch {
            return nil
          }
        }
      }
      for await done in group {
        if let done { replays.append(done) }
      }
      return replays
    }
  }
}

/// Tunes prompts about once a day, at a time the system picks when the Mac is not busy.
@MainActor
final class TuningScheduler {
  static let shared = TuningScheduler()

  /// A profile is tuned again once this many more dictations have been watched.
  nonisolated static let minimumNewExamples = 10

  private let settings = SettingsManager.shared
  private let profilesService = ProfilesService.shared
  private let historyManager = HistoryManager.shared
  private var activity: NSBackgroundActivityScheduler?

  func start() {
    guard activity == nil else { return }
    let activity = NSBackgroundActivityScheduler(
      identifier: "\(Bundle.main.bundleIdentifier ?? "io.littlecove.echo").prompt-tuning")
    activity.repeats = true
    activity.interval = 24 * 3600
    activity.tolerance = 6 * 3600
    activity.qualityOfService = .utility
    activity.schedule { completion in
      Task { @MainActor in
        await TuningScheduler.shared.tuneDueProfiles()
        completion(.finished)
      }
    }
    self.activity = activity
  }

  /// Tunes every profile that asks for it and has enough new evidence.
  func tuneDueProfiles() async {
    guard settings.enableHistory, settings.learnFromEdits else { return }
    for profile in profilesService.profiles
    where profile.isEnabled && profile.autoTuneEnabled && profile.postProcessingEnabled
      && profile.mode == .dictate
    {
      let lastRun = await PromptTuner.shared.runs(profileID: profile.id).first
      let fresh = await historyManager.observedDictationCount(
        profileID: profile.id, since: lastRun?.startedAt ?? .distantPast)
      guard fresh >= Self.minimumNewExamples else { continue }
      if let run = await PromptTuner.shared.tune(profileID: profile.id), run.outcome == .applied {
        AssistantNotifier.shared.post(
          title: "Echo improved “\(profile.title)”",
          body: run.summary ?? "Its clean-up prompt was updated from your corrections.",
          identifier: "tuning-\(run.id.uuidString)")
      }
    }
  }
}
