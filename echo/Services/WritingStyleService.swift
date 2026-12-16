import Foundation

/// Learns how the user writes from the text they have pasted with Echo, so text Echo writes
/// for them reads like theirs.
///
/// The result is a short description (the style card) kept in Application Support. It is
/// built from History, so it needs History to be on, and only when a writing feature is used
/// or the user asks for it: History text is sent to the model to build it.
@MainActor
final class WritingStyleService: ObservableObject {
  static let shared = WritingStyleService()

  struct Style: Codable, Equatable {
    var card: String
    var updatedAt: Date
    var sampleCount: Int
  }

  /// Fewer samples than this say too little about how someone writes.
  nonisolated static let minimumSamples = 12
  nonisolated static let maxSamples = 120
  nonisolated static let maxSampleCharacters = 500
  /// A card older than this is rebuilt the next time a writing feature is used.
  nonisolated static let staleAfter: TimeInterval = 7 * 24 * 3600

  @Published private(set) var style: Style?
  @Published private(set) var isRefreshing = false
  @Published private(set) var lastError: String?

  private let fileURL: URL
  private let settings = SettingsManager.shared
  private let historyManager = HistoryManager.shared
  private let loggerCategory = "WritingStyleService"

  init(fileURL: URL? = nil) {
    self.fileURL =
      fileURL
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Echo/writing-style.json")
    if let data = try? Data(contentsOf: self.fileURL) {
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      style = try? decoder.decode(Style.self, from: data)
    }
  }

  /// The style card to write with, or nil when the user turned style off or none is built.
  var card: String? {
    settings.useWritingStyle ? style?.card : nil
  }

  /// Rebuilds the card in the background when there is none or it is old. Called when a
  /// writing feature is used, so the next use has it.
  func refreshIfStale() {
    guard settings.useWritingStyle, settings.enableHistory, !isRefreshing else { return }
    if let style, Date().timeIntervalSince(style.updatedAt) < Self.staleAfter { return }
    Task { await refresh() }
  }

  /// Builds the card from recent History. Returns whether a card was saved.
  @discardableResult
  func refresh() async -> Bool {
    guard !isRefreshing else { return false }
    isRefreshing = true
    defer { isRefreshing = false }
    lastError = nil

    let samples = Self.samples(from: await historyManager.writingSamples(limit: Self.maxSamples))
    guard samples.count >= Self.minimumSamples else {
      lastError =
        "Echo needs at least \(Self.minimumSamples) dictations in History to learn from. It has \(samples.count)."
      return false
    }
    guard let (model, apiKey) = settings.mostCapableAssistantModel() else {
      lastError = AssistantError.noAPIKey.localizedDescription
      return false
    }

    do {
      let reply = try await APIClient.shared.chat(
        model: model, apiKey: apiKey,
        body: [
          "messages": Self.messages(samples: samples),
          "max_tokens": 1_500,
        ],
        purpose: .style)
      let card = reply.content.trimmingCharacters(in: .whitespacesAndNewlines)
      guard !card.isEmpty else { throw AssistantError.emptyReply }
      let style = Style(card: card, updatedAt: Date(), sampleCount: samples.count)
      self.style = style
      save(style)
      log(
        "Built the writing style from \(samples.count) samples with \(model.label)",
        category: loggerCategory, level: .info)
      return true
    } catch {
      lastError = error.localizedDescription
      log("Could not build the writing style: \(error)", category: loggerCategory, level: .warning)
      return false
    }
  }

  /// Forgets the card.
  func clear() {
    style = nil
    lastError = nil
    try? FileManager.default.removeItem(at: fileURL)
  }

  /// A few things the user recently wrote in one app, as examples of their register there.
  func examples(forApp appName: String?, limit: Int = 4) async -> [String] {
    guard settings.useWritingStyle, settings.enableHistory, let appName, !appName.isEmpty else {
      return []
    }
    let rows = await historyManager.writingSamples(inApp: appName, limit: limit * 3)
    return Array(Self.samples(from: rows).map(\.text).prefix(limit))
  }

  // MARK: - Samples and prompt

  struct Sample: Equatable {
    let app: String?
    let text: String
  }

  /// The text the user kept from each row, without repeats, clipped to a readable length.
  /// Agent tasks and one-word dictations are left out by the query.
  nonisolated static func samples(from rows: [TranscriptionHistory]) -> [Sample] {
    var seen = Set<String>()
    var samples: [Sample] = []
    for row in rows {
      let text = row.keptText.trimmingCharacters(in: .whitespacesAndNewlines)
      guard text.split(whereSeparator: \.isWhitespace).count >= 4, seen.insert(text).inserted
      else { continue }
      samples.append(
        Sample(app: row.applicationContext, text: String(text.prefix(maxSampleCharacters))))
    }
    return samples
  }

  nonisolated static let systemPrompt = """
    You study how one person writes and describe it for a ghostwriter who will write as them.

    The user message holds text this person wrote, each item marked with the app it was written in. Most of it was dictated and then tidied, so read it for voice, not for typing habits.

    Write a description of at most 250 words that a ghostwriter can follow. Cover what the samples show: how they open and close messages, sentence length and rhythm, how formal they are and how that shifts between apps, punctuation and capitalisation habits, words and phrases they reach for, whether they use emoji or exclamation marks, and whether they spell in British or American English.

    Describe habits only. Leave out names, facts, projects and topics from the samples: the description must not reveal what they wrote about. If the samples do not show a habit, say nothing about it rather than guessing.

    Reply with the description only, as plain text.
    """

  nonisolated static func messages(samples: [Sample]) -> [[String: String]] {
    let body = samples.enumerated().map { index, sample in
      "\(index + 1). [\(sample.app ?? "Unknown app")] \(sample.text)"
    }.joined(separator: "\n\n")
    return [
      ["role": "system", "content": systemPrompt],
      ["role": "user", "content": body],
    ]
  }

  // MARK: - Storage

  private func save(_ style: Style) {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    do {
      try FileManager.default.createDirectory(
        at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
      try encoder.encode(style).write(to: fileURL, options: .atomic)
    } catch {
      log("Could not save the writing style: \(error)", category: loggerCategory, level: .warning)
    }
  }
}
