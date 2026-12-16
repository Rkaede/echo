import Foundation

/// Manager for transcription history operations
/// Uses the centralized HistoryRepository for all database operations
@MainActor
class HistoryManager: ObservableObject {
  static let shared = HistoryManager()

  @Published var recentTranscriptions: [TranscriptionHistory] = []
  @Published var allTranscriptions: [TranscriptionHistory] = []
  @Published var totalCount: Int = 0
  @Published var searchError: String? = nil

  private let repository = HistoryRepository.shared

  private init() {
    Task {
      await loadInitialData()
    }
  }

  private func loadInitialData() async {
    let all = await repository.getAllTranscriptions()
    let recent = Array(all.prefix(10))
    let count = await repository.getTotalCount()

    self.allTranscriptions = all
    self.recentTranscriptions = recent
    self.totalCount = count
  }

  // Public method to force-refresh published state from the database
  func refresh() {
    print("HistoryManager: Refresh requested - reloading transcriptions and counts")
    self.loadAllTranscriptions()
    self.loadRecentTranscriptions()
    self.updateTotalCount()
  }

  private func loadAllTranscriptions() {
    Task {
      let all = await repository.getAllTranscriptions()
      self.allTranscriptions = all
    }
  }

  private func loadRecentTranscriptions() {
    Task {
      let all = await repository.getAllTranscriptions(limit: 10)
      self.recentTranscriptions = all
    }
  }

  private func updateTotalCount() {
    Task {
      let count = await repository.getTotalCount()
      self.totalCount = count
    }
  }

  /// Saves in the background. The returned task finishes when the row is written.
  @discardableResult
  func saveTranscription(_ transcription: TranscriptionHistory) -> Task<Bool, Never> {
    Task {
      let success = await repository.saveTranscription(transcription)
      if success {
        await refreshData()
      }
      return success
    }
  }

  /// Adds the outcome of clean-up to a saved dictation once `save` (from `saveTranscription`)
  /// has written its row. `text` is `nil` when clean-up failed.
  func savePostProcessing(
    id: UUID, text: String?, model: String, duration: TimeInterval, after save: Task<Bool, Never>
  ) {
    Task {
      guard await save.value else { return }
      if await repository.savePostProcessing(id: id, text: text, model: model, duration: duration)
      {
        await refreshData()
      }
    }
  }

  /// Adds a dictation's latency figures once `save` has written its row. `recordStopToPaste`
  /// is false for anything that is not a successful dictation paste (notes, agents, retries,
  /// failed pastes), so those stay out of the stop-to-paste figures.
  func saveLatency(
    id: UUID, latency: DictationLatency, recordStopToPaste: Bool, after save: Task<Bool, Never>
  ) {
    Task {
      guard await save.value else { return }
      _ = await repository.saveLatency(
        id: id, latency: latency, recordStopToPaste: recordStopToPaste)
    }
  }

  /// Records what became of a dictation's pasted text once `save` has written its row.
  func saveEditOutcome(
    id: UUID, outcome: EditOutcome, finalText: String?, after save: Task<Bool, Never>? = nil
  ) {
    Task {
      if let save, await !save.value { return }
      if await repository.saveEditOutcome(id: id, outcome: outcome, finalText: finalText) {
        await refreshData()
      }
    }
  }

  func observedDictations(profileID: String, limit: Int = 400) async -> [TranscriptionHistory] {
    await repository.observedDictations(profileID: profileID, limit: limit)
  }

  func observedDictationCount(profileID: String, since: Date) async -> Int {
    await repository.observedDictationCount(profileID: profileID, since: since)
  }

  func transcription(id: UUID) async -> TranscriptionHistory? {
    await repository.transcription(id: id)
  }

  func corrections(limit: Int) async -> [TranscriptionHistory] {
    await repository.corrections(limit: limit)
  }

  func editCounts() async -> EditCounts {
    await repository.editCounts()
  }

  func writingSamples(limit: Int) async -> [TranscriptionHistory] {
    await repository.writingSamples(limit: limit)
  }

  func writingSamples(inApp appName: String, limit: Int) async -> [TranscriptionHistory] {
    await repository.writingSamples(inApp: appName, limit: limit)
  }

  /// The figures behind Statistics; see `HistoryRepository.getDictationStats`.
  func dictationStats(since: Date? = nil) async -> [DictationStat] {
    await repository.getDictationStats(since: since)
  }

  /// What every request cost; see `CostRepository`.
  func costs(since: Date? = nil) async -> [APICost] {
    await CostRepository.shared.costs(since: since)
  }

  func searchWithSnippets(query: String, limit: Int = 100) async -> [(TranscriptionHistory, String)]
  {
    let result = await repository.searchWithSnippets(query: query, limit: limit)

    switch result {
    case .success:
      self.searchError = nil
    case .failure(let error):
      self.searchError = error.errorDescription
    }

    switch result {
    case .success(let results):
      return results
    case .failure:
      return []
    }
  }

  func deleteTranscription(id: UUID) {
    Task {
      // First get the transcription to check for audio file
      let transcription = allTranscriptions.first { $0.id == id }

      let success = await repository.deleteTranscription(id: id)
      if success {
        // Delete associated audio file if it exists
        if let audioRef = transcription?.audioFileReference, !audioRef.isEmpty {
          AudioStorageManager.shared.deleteAudioFile(at: audioRef)
        }

        await refreshData()
      }
    }
  }

  func deleteAllTranscriptions() {
    Task {
      let success = await repository.deleteAllTranscriptions()
      if success {
        // Delete all associated audio files
        AudioStorageManager.shared.deleteAllAudioFiles()

        self.allTranscriptions = []
        self.recentTranscriptions = []
        self.totalCount = 0
      }
    }
  }

  private func refreshData() async {
    let all = await repository.getAllTranscriptions()
    let recent = Array(all.prefix(10))
    let count = await repository.getTotalCount()

    self.allTranscriptions = all
    self.recentTranscriptions = recent
    self.totalCount = count
  }
}
