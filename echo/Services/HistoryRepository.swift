import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

enum HistoryError: Error, LocalizedError {
  case fts5NotAvailable(String)

  var errorDescription: String? {
    switch self {
    case .fts5NotAvailable(let message):
      return "FTS5 search failed: \(message)"
    }
  }
}

/// Repository for managing transcription history operations
/// Uses the centralized DatabaseService for all database access
@MainActor
class HistoryRepository {
  static let shared = HistoryRepository()

  private init() {}

  /// Rows whose text was tidied by ElevenLabs during live transcription rather than by the
  /// profile's clean-up prompt. Clean-up statistics and prompt tuning leave them out.
  static let notNativelyEdited =
    "COALESCE(post_processing_model, '') != '\(LiveTranscriptionConfig.nativeEditingModelID)'"

  // MARK: - Public API

  func saveTranscription(_ transcription: TranscriptionHistory) async -> Bool {
    let insertSQL = """
          INSERT INTO transcription_history
          (id, timestamp, transcribed_text, duration, audio_file_reference, language_detected,
           model_used, word_count, application_context, upload_time, groq_processing_time,
           total_transcription_time, confidence, did_fail, error_message, error_category,
           pure_upload_time, download_time, total_network_time, profile_id, requested_model,
           kind, screen_context, post_processed_text, post_processing_model)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """

    var statement: OpaquePointer?
    var success = false

    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else {
      print("HistoryRepository: Failed to get database connection")
      return false
    }

    if sqlite3_prepare_v2(db, insertSQL, -1, &statement, nil) == SQLITE_OK {
      sqlite3_bind_text(
        statement, 1, (transcription.id.uuidString as NSString).utf8String, -1, SQLITE_TRANSIENT)
      sqlite3_bind_double(statement, 2, transcription.timestamp.timeIntervalSince1970)
      sqlite3_bind_text(
        statement, 3, (transcription.transcribedText as NSString).utf8String, -1, SQLITE_TRANSIENT)
      sqlite3_bind_double(statement, 4, transcription.duration)

      if let audioRef = transcription.audioFileReference {
        sqlite3_bind_text(statement, 5, (audioRef as NSString).utf8String, -1, SQLITE_TRANSIENT)
      } else {
        sqlite3_bind_null(statement, 5)
      }

      if let language = transcription.languageDetected {
        sqlite3_bind_text(statement, 6, (language as NSString).utf8String, -1, SQLITE_TRANSIENT)
      } else {
        sqlite3_bind_null(statement, 6)
      }

      sqlite3_bind_text(
        statement, 7, (transcription.modelUsed as NSString).utf8String, -1, SQLITE_TRANSIENT)
      sqlite3_bind_int(statement, 8, Int32(transcription.wordCount))

      if let appContext = transcription.applicationContext {
        sqlite3_bind_text(statement, 9, (appContext as NSString).utf8String, -1, SQLITE_TRANSIENT)
      } else {
        sqlite3_bind_null(statement, 9)
      }

      sqlite3_bind_double(statement, 10, transcription.uploadTime)
      sqlite3_bind_double(statement, 11, transcription.groqProcessingTime)
      sqlite3_bind_double(statement, 12, transcription.totalTranscriptionTime)

      if let confidence = transcription.confidence {
        sqlite3_bind_double(statement, 13, confidence)
      } else {
        sqlite3_bind_null(statement, 13)
      }

      sqlite3_bind_int(statement, 14, transcription.didFail ? 1 : 0)

      if let errorMessage = transcription.errorMessage {
        sqlite3_bind_text(
          statement, 15, (errorMessage as NSString).utf8String, -1, SQLITE_TRANSIENT)
      } else {
        sqlite3_bind_null(statement, 15)
      }

      if let errorCategory = transcription.errorCategory {
        sqlite3_bind_text(
          statement, 16, (errorCategory as NSString).utf8String, -1, SQLITE_TRANSIENT)
      } else {
        sqlite3_bind_null(statement, 16)
      }

      sqlite3_bind_double(statement, 17, transcription.pureUploadTime)
      sqlite3_bind_double(statement, 18, transcription.downloadTime)
      sqlite3_bind_double(statement, 19, transcription.totalNetworkTime)

      if let profileId = transcription.profileId {
        sqlite3_bind_text(statement, 20, (profileId as NSString).utf8String, -1, SQLITE_TRANSIENT)
      } else {
        sqlite3_bind_null(statement, 20)
      }

      if let requestedModel = transcription.requestedModel {
        sqlite3_bind_text(
          statement, 21, (requestedModel as NSString).utf8String, -1, SQLITE_TRANSIENT)
      } else {
        sqlite3_bind_null(statement, 21)
      }

      sqlite3_bind_text(
        statement, 22, (transcription.kind.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
      bindOptionalText(statement, 23, transcription.screenContext)
      // Set when the row is written whole (a draft). Dictations add theirs after clean-up.
      bindOptionalText(statement, 24, transcription.postProcessedText)
      bindOptionalText(statement, 25, transcription.postProcessingModel)

      if sqlite3_step(statement) == SQLITE_DONE {
        print("Transcription saved successfully")
        success = true
      } else {
        print("Could not save transcription")
      }
    }

    sqlite3_finalize(statement)
    return success
  }

  /// Stores the outcome of clean-up for a saved dictation, next to its raw transcript: the
  /// cleaned text that was pasted, or `nil` when clean-up failed and the raw text was pasted.
  func savePostProcessing(
    id: UUID, text: String?, model: String, duration: TimeInterval
  ) async -> Bool {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else {
      print("HistoryRepository: Failed to get database connection")
      return false
    }

    let updateSQL = """
          UPDATE transcription_history
          SET post_processed_text = ?, post_processing_model = ?, post_processing_time = ?,
              post_processing_failed = ?
          WHERE id = ?;
      """
    var statement: OpaquePointer?
    var success = false
    if sqlite3_prepare_v2(db, updateSQL, -1, &statement, nil) == SQLITE_OK {
      if let text {
        sqlite3_bind_text(statement, 1, (text as NSString).utf8String, -1, SQLITE_TRANSIENT)
      } else {
        sqlite3_bind_null(statement, 1)
      }
      sqlite3_bind_text(statement, 2, (model as NSString).utf8String, -1, SQLITE_TRANSIENT)
      sqlite3_bind_double(statement, 3, duration)
      sqlite3_bind_int(statement, 4, text == nil ? 1 : 0)
      sqlite3_bind_text(statement, 5, (id.uuidString as NSString).utf8String, -1, SQLITE_TRANSIENT)
      success = sqlite3_step(statement) == SQLITE_DONE
    }
    sqlite3_finalize(statement)
    return success
  }

  /// Stores a dictation's latency figures next to it. Values that were not measured stay
  /// NULL. No text is stored.
  func saveLatency(id: UUID, latency: DictationLatency, recordStopToPaste: Bool) async -> Bool {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else { return false }

    let updateSQL = """
          UPDATE transcription_history
          SET mic_ready_latency = ?, first_audio_latency = ?, stop_to_paste_latency = ?,
              input_wireless = ?, connection_reused = ?, transcription_path = ?,
              latency_stages = ?
          WHERE id = ?;
      """
    var statement: OpaquePointer?
    var success = false
    if sqlite3_prepare_v2(db, updateSQL, -1, &statement, nil) == SQLITE_OK {
      func bindDouble(_ index: Int32, _ value: Double?) {
        if let value { sqlite3_bind_double(statement, index, value) } else { sqlite3_bind_null(statement, index) }
      }
      func bindBool(_ index: Int32, _ value: Bool?) {
        if let value { sqlite3_bind_int(statement, index, value ? 1 : 0) } else { sqlite3_bind_null(statement, index) }
      }
      bindDouble(1, latency.micReadyLatency)
      bindDouble(2, latency.firstAudioLatency)
      bindDouble(3, recordStopToPaste ? latency.stopToPasteLatency : nil)
      bindBool(4, latency.inputWireless)
      bindBool(5, latency.connectionReused)
      sqlite3_bind_text(statement, 6, (latency.path.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
      bindOptionalText(statement, 7, latency.stagesJSON)
      sqlite3_bind_text(statement, 8, (id.uuidString as NSString).utf8String, -1, SQLITE_TRANSIENT)
      success = sqlite3_step(statement) == SQLITE_DONE
    }
    sqlite3_finalize(statement)
    return success
  }

  /// The figures Statistics is built from, oldest first, without any transcript text. Failed
  /// dictations are included. `since` limits the rows to those at or after that time.
  ///
  /// Drafts were never spoken, so they are left out. Text Echo wrote from an instruction
  /// counts as a dictation, but its writing model is not a clean-up model.
  func getDictationStats(since: Date? = nil) async -> [DictationStat] {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else {
      print("HistoryRepository: Failed to get database connection")
      return []
    }

    let selectSQL = """
          SELECT timestamp, duration, word_count, model_used, requested_model,
                 total_transcription_time, did_fail,
                 CASE WHEN kind = 'dictation' AND \(Self.notNativelyEdited) THEN post_processing_model END,
                 CASE WHEN kind = 'dictation' AND \(Self.notNativelyEdited) THEN post_processing_time END,
                 CASE WHEN kind = 'dictation' AND \(Self.notNativelyEdited) THEN post_processing_failed ELSE 0 END,
                 mic_ready_latency, first_audio_latency, stop_to_paste_latency,
                 input_wireless, connection_reused, transcription_path
          FROM transcription_history
          WHERE timestamp >= ? AND kind != 'draft'
          ORDER BY timestamp;
      """
    var statement: OpaquePointer?
    var rows: [DictationStat] = []
    if sqlite3_prepare_v2(db, selectSQL, -1, &statement, nil) == SQLITE_OK {
      sqlite3_bind_double(statement, 1, since?.timeIntervalSince1970 ?? 0)
      func text(_ index: Int32) -> String? {
        sqlite3_column_text(statement, index).map { String(cString: $0) }
      }
      func optionalDouble(_ index: Int32) -> Double? {
        sqlite3_column_type(statement, index) == SQLITE_NULL
          ? nil : sqlite3_column_double(statement, index)
      }
      while sqlite3_step(statement) == SQLITE_ROW {
        rows.append(
          DictationStat(
            timestamp: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
            duration: sqlite3_column_double(statement, 1),
            wordCount: Int(sqlite3_column_int(statement, 2)),
            modelUsed: text(3) ?? "",
            requestedModel: text(4),
            transcriptionTime: sqlite3_column_double(statement, 5),
            didFail: sqlite3_column_int(statement, 6) == 1,
            cleanupModel: text(7),
            cleanupTime: sqlite3_column_type(statement, 8) == SQLITE_NULL
              ? nil : sqlite3_column_double(statement, 8),
            cleanupFailed: sqlite3_column_int(statement, 9) == 1,
            micReadyLatency: optionalDouble(10),
            firstAudioLatency: optionalDouble(11),
            stopToPasteLatency: optionalDouble(12),
            inputWireless: optionalDouble(13).map { $0 != 0 },
            connectionReused: optionalDouble(14).map { $0 != 0 },
            transcriptionPath: text(15).flatMap(TranscriptionPath.init(rawValue:))))
      }
    } else {
      print(
        "HistoryRepository: Failed to prepare getDictationStats query: \(String(cString: sqlite3_errmsg(db)))"
      )
    }
    sqlite3_finalize(statement)
    return rows
  }

  /// Records what became of pasted text: unchanged, or edited to `finalText`.
  func saveEditOutcome(id: UUID, outcome: EditOutcome, finalText: String?) async -> Bool {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else { return false }

    let updateSQL =
      "UPDATE transcription_history SET edit_outcome = ?, final_text = ? WHERE id = ?;"
    var statement: OpaquePointer?
    var success = false
    if sqlite3_prepare_v2(db, updateSQL, -1, &statement, nil) == SQLITE_OK {
      sqlite3_bind_text(statement, 1, (outcome.rawValue as NSString).utf8String, -1, SQLITE_TRANSIENT)
      bindOptionalText(statement, 2, finalText)
      sqlite3_bind_text(statement, 3, (id.uuidString as NSString).utf8String, -1, SQLITE_TRANSIENT)
      success = sqlite3_step(statement) == SQLITE_DONE
    }
    sqlite3_finalize(statement)
    return success
  }

  /// Rows matching `filter` (a SQL condition over `transcription_history`), newest first.
  /// Failed dictations are always left out. `bind` fills the condition's parameters.
  private func rows(
    where filter: String, limit: Int, bind: (OpaquePointer?) -> Void = { _ in }
  ) async -> [TranscriptionHistory] {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else { return [] }

    let selectSQL = """
          SELECT * FROM transcription_history
          WHERE did_fail = 0 AND \(filter)
          ORDER BY timestamp DESC
          LIMIT \(limit);
      """
    var statement: OpaquePointer?
    var rows: [TranscriptionHistory] = []
    if sqlite3_prepare_v2(db, selectSQL, -1, &statement, nil) == SQLITE_OK {
      bind(statement)
      while sqlite3_step(statement) == SQLITE_ROW {
        if let row = parseTranscriptionFromRow(statement) { rows.append(row) }
      }
    } else {
      print("HistoryRepository: query failed: \(String(cString: sqlite3_errmsg(db)))")
    }
    sqlite3_finalize(statement)
    return rows
  }

  /// A profile's cleaned dictations whose text Echo watched after pasting, newest first.
  /// These are what prompt tuning learns from and scores against.
  func observedDictations(profileID: String, limit: Int) async -> [TranscriptionHistory] {
    await rows(
      where: """
        kind = 'dictation' AND profile_id = ? AND post_processed_text IS NOT NULL
        AND edit_outcome IS NOT NULL AND \(Self.notNativelyEdited)
        """,
      limit: limit
    ) { statement in
      sqlite3_bind_text(statement, 1, (profileID as NSString).utf8String, -1, SQLITE_TRANSIENT)
    }
  }

  func transcription(id: UUID) async -> TranscriptionHistory? {
    await rows(where: "id = ?", limit: 1) { statement in
      sqlite3_bind_text(statement, 1, (id.uuidString as NSString).utf8String, -1, SQLITE_TRANSIENT)
    }.first
  }

  /// Pasted texts the user went on to change, newest first.
  func corrections(limit: Int) async -> [TranscriptionHistory] {
    await rows(where: "edit_outcome = 'edited' AND final_text IS NOT NULL", limit: limit)
  }

  /// How many pasted texts Echo followed, and how many of them the user changed.
  func editCounts() async -> EditCounts {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else { return EditCounts() }
    let countSQL = """
          SELECT COUNT(*), COUNT(final_text) FROM transcription_history
          WHERE did_fail = 0 AND edit_outcome IS NOT NULL;
      """
    var statement: OpaquePointer?
    var counts = EditCounts()
    if sqlite3_prepare_v2(db, countSQL, -1, &statement, nil) == SQLITE_OK,
      sqlite3_step(statement) == SQLITE_ROW
    {
      counts.followed = Int(sqlite3_column_int(statement, 0))
      counts.changed = Int(sqlite3_column_int(statement, 1))
    }
    sqlite3_finalize(statement)
    return counts
  }

  /// How many of a profile's watched dictations are newer than `since`.
  func observedDictationCount(profileID: String, since: Date) async -> Int {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else { return 0 }
    let countSQL = """
          SELECT COUNT(*) FROM transcription_history
          WHERE did_fail = 0 AND kind = 'dictation' AND profile_id = ?
            AND post_processed_text IS NOT NULL AND edit_outcome IS NOT NULL AND timestamp > ?
            AND \(Self.notNativelyEdited);
      """
    var statement: OpaquePointer?
    var count = 0
    if sqlite3_prepare_v2(db, countSQL, -1, &statement, nil) == SQLITE_OK {
      sqlite3_bind_text(statement, 1, (profileID as NSString).utf8String, -1, SQLITE_TRANSIENT)
      sqlite3_bind_double(statement, 2, since.timeIntervalSince1970)
      if sqlite3_step(statement) == SQLITE_ROW { count = Int(sqlite3_column_int(statement, 0)) }
    }
    sqlite3_finalize(statement)
    return count
  }

  /// Recent text the user pasted, for learning how they write. Agent tasks are left out:
  /// they are requests, not writing.
  func writingSamples(limit: Int) async -> [TranscriptionHistory] {
    await rows(where: "kind != 'agent' AND word_count >= 4", limit: limit)
  }

  /// The most recent text the user pasted into one app.
  func writingSamples(inApp appName: String, limit: Int) async -> [TranscriptionHistory] {
    await rows(where: "kind != 'agent' AND application_context = ?", limit: limit) { statement in
      sqlite3_bind_text(statement, 1, (appName as NSString).utf8String, -1, SQLITE_TRANSIENT)
    }
  }

  func searchWithSnippets(query: String, limit: Int = 100) async -> Result<
    [(TranscriptionHistory, String)], HistoryError
  > {
    var results: [(TranscriptionHistory, String)] = []

    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else {
      return .failure(.fts5NotAvailable("Database connection unavailable"))
    }

    // Process query to enable prefix matching
    let processedQuery = processQueryForPrefixMatching(query)

    let searchSQL = """
          SELECT th.*, snippet(transcription_fts, 0, '<b>', '</b>', '...', 32) as snippet
          FROM transcription_history th
          JOIN transcription_fts fts ON th.rowid = fts.rowid
          WHERE transcription_fts MATCH ? AND th.did_fail = 0
          ORDER BY bm25(transcription_fts)
          LIMIT ?;
      """

    var statement: OpaquePointer?

    if sqlite3_prepare_v2(db, searchSQL, -1, &statement, nil) == SQLITE_OK {
      sqlite3_bind_text(statement, 1, (processedQuery as NSString).utf8String, -1, SQLITE_TRANSIENT)
      sqlite3_bind_int(statement, 2, Int32(limit))

      while sqlite3_step(statement) == SQLITE_ROW {
        if let transcription = parseTranscriptionFromRow(statement) {
          // The snippet follows every history column, however many the table has.
          let snippetIndex = sqlite3_column_count(statement) - 1
          let snippet = String(cString: sqlite3_column_text(statement, snippetIndex))
          results.append((transcription, snippet))
        }
      }
      sqlite3_finalize(statement)
      return .success(results)
    } else {
      let errorMessage = String(cString: sqlite3_errmsg(db))
      sqlite3_finalize(statement)
      return .failure(.fts5NotAvailable(errorMessage))
    }
  }

  /// The dictations History lists, newest first. Failed dictations (kept for Statistics) have
  /// no text and are left out, as they are from the count and from search.
  func getAllTranscriptions(limit: Int = 100, offset: Int = 0) async -> [TranscriptionHistory] {
    var transcriptions: [TranscriptionHistory] = []

    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else {
      print("HistoryRepository: Failed to get database connection")
      return []
    }

    let selectSQL = """
          SELECT * FROM transcription_history
          WHERE did_fail = 0
          ORDER BY timestamp DESC
          LIMIT ? OFFSET ?;
      """

    var statement: OpaquePointer?

    if sqlite3_prepare_v2(db, selectSQL, -1, &statement, nil) == SQLITE_OK {
      sqlite3_bind_int(statement, 1, Int32(limit))
      sqlite3_bind_int(statement, 2, Int32(offset))

      while sqlite3_step(statement) == SQLITE_ROW {
        if let transcription = parseTranscriptionFromRow(statement) {
          transcriptions.append(transcription)
        }
      }
    } else {
      print(
        "HistoryRepository: Failed to prepare getAllTranscriptions query: \(String(cString: sqlite3_errmsg(db)))"
      )
    }

    sqlite3_finalize(statement)
    return transcriptions
  }

  func deleteTranscription(id: UUID) async -> Bool {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else {
      print("HistoryRepository: Failed to get database connection")
      return false
    }

    let deleteSQL = "DELETE FROM transcription_history WHERE id = ?;"
    var statement: OpaquePointer?
    var success = false

    if sqlite3_prepare_v2(db, deleteSQL, -1, &statement, nil) == SQLITE_OK {
      sqlite3_bind_text(statement, 1, (id.uuidString as NSString).utf8String, -1, SQLITE_TRANSIENT)

      if sqlite3_step(statement) == SQLITE_DONE {
        success = true
      }
    }

    sqlite3_finalize(statement)
    // The money was still spent, so its cost stays in the totals without the link.
    if success {
      sqlite3_exec(
        db, "UPDATE api_costs SET history_id = NULL WHERE history_id = '\(id.uuidString)';", nil, nil,
        nil)
    }
    return success
  }

  func deleteAllTranscriptions() async -> Bool {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else {
      print("HistoryRepository: Failed to get database connection")
      return false
    }

    let deleteSQL = "DELETE FROM transcription_history; DELETE FROM api_costs;"
    return sqlite3_exec(db, deleteSQL, nil, nil, nil) == SQLITE_OK
  }

  func getTotalCount() async -> Int {
    guard let conn = await DatabaseService.shared.connection(),
      let db = conn.opaquePointer
    else {
      print("HistoryRepository: Failed to get database connection")
      return 0
    }

    let countSQL = "SELECT COUNT(*) FROM transcription_history WHERE did_fail = 0;"
    var stmt: OpaquePointer?
    var count = 0

    if sqlite3_prepare_v2(db, countSQL, -1, &stmt, nil) == SQLITE_OK,
      sqlite3_step(stmt) == SQLITE_ROW
    {
      count = Int(sqlite3_column_int(stmt, 0))
    }
    sqlite3_finalize(stmt)
    return count
  }

  // MARK: - Private Helpers

  private func processQueryForPrefixMatching(_ query: String) -> String {
    let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)

    // Handle empty query
    guard !trimmedQuery.isEmpty else { return "" }

    // If the query is wrapped in quotes, preserve it as an exact phrase search
    if trimmedQuery.hasPrefix("\"") && trimmedQuery.hasSuffix("\"") && trimmedQuery.count > 2 {
      // Escape any internal quotes and return as-is for phrase matching
      let innerQuery = String(trimmedQuery.dropFirst().dropLast())
      let escapedInnerQuery = innerQuery.replacingOccurrences(of: "\"", with: "\"\"")
      return "\"\(escapedInnerQuery)\""
    }

    // Split query into terms and add prefix wildcards
    let terms = trimmedQuery.components(separatedBy: .whitespacesAndNewlines)
      .filter { !$0.isEmpty }
      .map { term in
        // Escape quotes in individual terms
        let escapedTerm = term.replacingOccurrences(of: "\"", with: "\"\"")

        // Don't add wildcard if term already ends with wildcard or is very short
        if escapedTerm.hasSuffix("*") || escapedTerm.count < 2 {
          return escapedTerm
        }

        return "\(escapedTerm)*"
      }

    // Join terms with AND logic (space-separated)
    return terms.joined(separator: " ")
  }

  private func parseTranscriptionFromRow(_ statement: OpaquePointer?) -> TranscriptionHistory? {
    guard let statement = statement else { return nil }

    let idString = String(cString: sqlite3_column_text(statement, 0))
    guard let id = UUID(uuidString: idString) else { return nil }

    let timestamp = Date(timeIntervalSince1970: sqlite3_column_double(statement, 1))
    let transcribedText = String(cString: sqlite3_column_text(statement, 2))
    let duration = sqlite3_column_double(statement, 3)

    let audioFileReference: String? = {
      if sqlite3_column_type(statement, 4) == SQLITE_NULL {
        return nil
      }
      return String(cString: sqlite3_column_text(statement, 4))
    }()

    let languageDetected: String? = {
      if sqlite3_column_type(statement, 5) == SQLITE_NULL {
        return nil
      }
      return String(cString: sqlite3_column_text(statement, 5))
    }()

    let modelUsed = String(cString: sqlite3_column_text(statement, 6))
    let wordCount = Int(sqlite3_column_int(statement, 7))

    let applicationContext: String? = {
      if sqlite3_column_type(statement, 8) == SQLITE_NULL {
        return nil
      }
      return String(cString: sqlite3_column_text(statement, 8))
    }()

    let uploadTime = sqlite3_column_double(statement, 9)
    let groqProcessingTime = sqlite3_column_double(statement, 10)
    let totalTranscriptionTime = sqlite3_column_double(statement, 11)

    let confidence: Double? = {
      if sqlite3_column_type(statement, 12) == SQLITE_NULL {
        return nil
      }
      return sqlite3_column_double(statement, 12)
    }()

    let didFail: Bool = {
      if sqlite3_column_type(statement, 13) == SQLITE_NULL {
        return false
      }
      return sqlite3_column_int(statement, 13) == 1
    }()

    let errorMessage: String? = {
      if sqlite3_column_type(statement, 14) == SQLITE_NULL {
        return nil
      }
      return String(cString: sqlite3_column_text(statement, 14))
    }()

    let errorCategory: String? = {
      if sqlite3_column_type(statement, 15) == SQLITE_NULL {
        return nil
      }
      return String(cString: sqlite3_column_text(statement, 15))
    }()

    let pureUploadTime = sqlite3_column_double(statement, 16)
    let downloadTime = sqlite3_column_double(statement, 17)
    let totalNetworkTime = sqlite3_column_double(statement, 18)

    // Columns added from schema v8 on are read by name, as they follow the original columns.
    var addedColumns: [String: String] = [:]
    for index in stride(from: Int32(19), to: sqlite3_column_count(statement), by: 1) {
      guard let name = sqlite3_column_name(statement, index),
        let value = sqlite3_column_text(statement, index)
      else { continue }
      addedColumns[String(cString: name)] = String(cString: value)
    }

    return TranscriptionHistory(
      id: id,
      timestamp: timestamp,
      transcribedText: transcribedText,
      duration: duration,
      audioFileReference: audioFileReference,
      languageDetected: languageDetected,
      modelUsed: modelUsed,
      wordCount: wordCount,
      applicationContext: applicationContext,
      uploadTime: uploadTime,
      pureUploadTime: pureUploadTime,
      downloadTime: downloadTime,
      totalNetworkTime: totalNetworkTime,
      groqProcessingTime: groqProcessingTime,
      totalTranscriptionTime: totalTranscriptionTime,
      confidence: confidence,
      searchSnippet: nil,
      didFail: didFail,
      errorMessage: errorMessage,
      errorCategory: errorCategory,
      profileId: addedColumns["profile_id"],
      postProcessedText: addedColumns["post_processed_text"],
      postProcessingModel: addedColumns["post_processing_model"],
      requestedModel: addedColumns["requested_model"],
      kind: addedColumns["kind"].flatMap(HistoryKind.init(rawValue:)) ?? .dictation,
      finalText: addedColumns["final_text"],
      editOutcome: addedColumns["edit_outcome"].flatMap(EditOutcome.init(rawValue:)),
      screenContext: addedColumns["screen_context"]
    )
  }

  private func bindOptionalText(_ statement: OpaquePointer?, _ index: Int32, _ value: String?) {
    if let value {
      sqlite3_bind_text(statement, index, (value as NSString).utf8String, -1, SQLITE_TRANSIENT)
    } else {
      sqlite3_bind_null(statement, index)
    }
  }
}
