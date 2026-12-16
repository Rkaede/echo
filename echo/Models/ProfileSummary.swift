import Foundation

/// The short descriptions of a profile that the Profiles list and the profile editor show.
enum ProfileSummary {
  /// One line for the Profiles list: the transcription model, then what happens to the text.
  /// "Scribe v3 Live · Gemini 3.5 Flash-Lite", "Whisper Large V3 Turbo · no clean-up".
  static func line(for profile: Profile) -> String {
    "\(transcriptionLabel(for: profile)) · \(textHandling(for: profile))"
  }

  /// The second line of a row in the Profiles list: its state when that is not the usual one,
  /// then what it runs. "Default · Scribe v3 Live · no clean-up".
  static func row(for profile: Profile) -> String {
    var parts: [String] = []
    if profile.isDefault { parts.append("Default") }
    if !profile.isEnabled { parts.append("Disabled") }
    return (parts + [line(for: profile)]).joined(separator: " · ")
  }

  /// The title, or the title with the first free number after it when a profile has it already.
  static func freeTitle(_ title: String, taken: [String]) -> String {
    let taken = Set(taken.map { $0.lowercased() })
    guard taken.contains(title.lowercased()) else { return title }
    var number = 2
    while taken.contains("\(title) \(number)".lowercased()) { number += 1 }
    return "\(title) \(number)"
  }

  /// The live model when there is one, otherwise the upload model, or its stored ID when Echo
  /// no longer offers it.
  static func transcriptionLabel(for profile: Profile) -> String {
    if let config = profile.liveTranscriptionConfig {
      return config.model.label
    }
    return TranscriptionData.option(for: profile.transcriptionModel)?.label
      ?? profile.transcriptionModel
  }

  private static func textHandling(for profile: Profile) -> String {
    if profile.mode == .compose { return "writes for you" }
    if profile.liveTranscriptionConfig?.nativeEditing == true { return "tidied by ElevenLabs" }
    guard profile.postProcessingEnabled else { return "no clean-up" }
    return PostProcessingModelOption.resolve(profile.postProcessingModel).label
  }

  /// What is on among the editor's advanced settings, for the label of the closed fold:
  /// "reads the screen, learning". Only settings the fold would show count, so a setting left
  /// on under clean-up that is now off is not listed.
  static func advancedItems(for profile: Profile) -> [String] {
    var items: [String] = []
    let cleansUp = profile.mode == .dictate && profile.postProcessingEnabled
    if cleansUp && profile.usesScreenContext { items.append("reads the screen") }
    if cleansUp && profile.autoTuneEnabled { items.append("learning") }
    if profile.liveTranscriptionConfig?.nativeEditing == true { items.append("ElevenLabs tidy") }
    if profile.isDefault { items.append("default") }
    if !profile.isEnabled { items.append("disabled") }
    return items
  }
}
