import Foundation

/// One attempt to improve a profile's clean-up prompt from the user's corrections.
struct PromptTuningRun: Identifiable, Equatable {
  enum Outcome: String {
    /// The new prompt made fewer errors on dictations it had not seen, and is now in use.
    case applied
    /// A new prompt was written but did not do better, so the old one stays.
    case rejected
    /// Too few corrections to learn from, or nothing in them to fix.
    case skipped
    /// The run could not finish.
    case failed
  }

  /// A term the corrections showed Echo getting wrong.
  struct Term: Codable, Equatable {
    let term: String
    let heardAs: [String]
  }

  let id: UUID
  let profileID: String
  let startedAt: Date
  var finishedAt: Date?
  var outcome: Outcome
  /// Watched dictations the run had to work with, and how many of them the user corrected.
  var exampleCount: Int
  var correctionCount: Int
  /// The held-out dictations' length in words, and each prompt's word errors on them.
  var scoredWords: Int
  var baselineErrors: Int
  var candidateErrors: Int
  let oldPrompt: String
  var newPrompt: String?
  /// What changed, in a sentence or two, for the profile editor.
  var summary: String?
  var vocabulary: [Term]
  /// Why a run was skipped, rejected or failed.
  var message: String?
  var revertedAt: Date?

  /// Word error rates on the held-out dictations, as fractions.
  var baselineRate: Double { scoredWords > 0 ? Double(baselineErrors) / Double(scoredWords) : 0 }
  var candidateRate: Double { scoredWords > 0 ? Double(candidateErrors) / Double(scoredWords) : 0 }

  /// True while this run's prompt is the one it left in place.
  var isInEffect: Bool { outcome == .applied && revertedAt == nil }
}

/// A task the user spoke after the agent keyword, run in the background.
struct AgentTask: Identifiable, Equatable {
  enum Status: String {
    case running, done, failed, cancelled
  }

  /// One tool the agent used, for the Agents window.
  struct Step: Codable, Equatable {
    let tool: String
    let detail: String
  }

  let id: UUID
  let createdAt: Date
  var finishedAt: Date?
  let request: String
  var status: Status
  /// The agent's answer, or the reason it failed.
  var result: String?
  var steps: [Step]
  let applicationContext: String?
  let model: String

  /// The first line of the result: what the notification shows.
  var headline: String? {
    result?.split(whereSeparator: \.isNewline).first.map {
      String($0).trimmingCharacters(in: CharacterSet(charactersIn: "#* ").union(.whitespaces))
    }
  }
}
