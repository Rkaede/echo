import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Stores prompt tuning runs and agent tasks (schema v10) in Echo's database.
@MainActor
final class AssistantRepository {
  static let shared = AssistantRepository()

  private init() {}

  // MARK: - Prompt tuning runs

  @discardableResult
  func save(_ run: PromptTuningRun) async -> Bool {
    let vocabulary = (try? JSONEncoder().encode(run.vocabulary)).flatMap {
      String(data: $0, encoding: .utf8)
    }
    return await execute(
      """
      INSERT OR REPLACE INTO prompt_tuning_runs
      (id, profile_id, started_at, finished_at, outcome, example_count, correction_count,
       scored_words, baseline_errors, candidate_errors, old_prompt, new_prompt, summary,
       vocabulary, message, reverted_at)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
      """,
      [
        .text(run.id.uuidString), .text(run.profileID), .date(run.startedAt),
        .date(run.finishedAt), .text(run.outcome.rawValue), .int(run.exampleCount),
        .int(run.correctionCount), .int(run.scoredWords), .int(run.baselineErrors),
        .int(run.candidateErrors), .text(run.oldPrompt), .text(run.newPrompt),
        .text(run.summary), .text(vocabulary), .text(run.message), .date(run.revertedAt),
      ])
  }

  /// A profile's runs, newest first.
  func tuningRuns(profileID: String, limit: Int = 20) async -> [PromptTuningRun] {
    await query(
      """
      SELECT id, profile_id, started_at, finished_at, outcome, example_count, correction_count,
             scored_words, baseline_errors, candidate_errors, old_prompt, new_prompt, summary,
             vocabulary, message, reverted_at
      FROM prompt_tuning_runs WHERE profile_id = ? ORDER BY started_at DESC LIMIT ?;
      """,
      [.text(profileID), .int(limit)]
    ) { row in
      guard let id = row.text(0).flatMap(UUID.init(uuidString:)), let profileID = row.text(1),
        let outcome = row.text(4).flatMap(PromptTuningRun.Outcome.init(rawValue:))
      else { return nil }
      let vocabulary =
        row.text(13)?.data(using: .utf8).flatMap {
          try? JSONDecoder().decode([PromptTuningRun.Term].self, from: $0)
        } ?? []
      return PromptTuningRun(
        id: id, profileID: profileID, startedAt: row.date(2) ?? Date(), finishedAt: row.date(3),
        outcome: outcome, exampleCount: row.int(5), correctionCount: row.int(6),
        scoredWords: row.int(7), baselineErrors: row.int(8), candidateErrors: row.int(9),
        oldPrompt: row.text(10) ?? "", newPrompt: row.text(11), summary: row.text(12),
        vocabulary: vocabulary, message: row.text(14), revertedAt: row.date(15))
    }
  }

  // MARK: - Agent tasks

  @discardableResult
  func save(_ task: AgentTask) async -> Bool {
    let steps = (try? JSONEncoder().encode(task.steps)).flatMap {
      String(data: $0, encoding: .utf8)
    }
    return await execute(
      """
      INSERT OR REPLACE INTO agent_tasks
      (id, created_at, finished_at, request, status, result, steps, application_context, model)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
      """,
      [
        .text(task.id.uuidString), .date(task.createdAt), .date(task.finishedAt),
        .text(task.request), .text(task.status.rawValue), .text(task.result), .text(steps),
        .text(task.applicationContext), .text(task.model),
      ])
  }

  /// Agent tasks, newest first.
  func agentTasks(limit: Int = 100) async -> [AgentTask] {
    await query(
      """
      SELECT id, created_at, finished_at, request, status, result, steps, application_context,
             model
      FROM agent_tasks ORDER BY created_at DESC LIMIT ?;
      """,
      [.int(limit)]
    ) { row in
      guard let id = row.text(0).flatMap(UUID.init(uuidString:)),
        let status = row.text(4).flatMap(AgentTask.Status.init(rawValue:))
      else { return nil }
      let steps =
        row.text(6)?.data(using: .utf8).flatMap {
          try? JSONDecoder().decode([AgentTask.Step].self, from: $0)
        } ?? []
      return AgentTask(
        id: id, createdAt: row.date(1) ?? Date(), finishedAt: row.date(2),
        request: row.text(3) ?? "", status: status, result: row.text(5), steps: steps,
        applicationContext: row.text(7), model: row.text(8) ?? "")
    }
  }

  @discardableResult
  func deleteAgentTask(id: UUID) async -> Bool {
    await execute("DELETE FROM agent_tasks WHERE id = ?;", [.text(id.uuidString)])
  }

  /// Deletes every task that is no longer running.
  @discardableResult
  func deleteFinishedAgentTasks() async -> Bool {
    await execute("DELETE FROM agent_tasks WHERE status != 'running';", [])
  }

  // MARK: - SQLite

  private enum Value {
    case text(String?)
    case int(Int)
    case date(Date?)
  }

  /// One result row, read by column index.
  private struct Row {
    let statement: OpaquePointer?

    func text(_ index: Int32) -> String? {
      sqlite3_column_text(statement, index).map { String(cString: $0) }
    }

    func int(_ index: Int32) -> Int {
      Int(sqlite3_column_int64(statement, index))
    }

    func date(_ index: Int32) -> Date? {
      sqlite3_column_type(statement, index) == SQLITE_NULL
        ? nil : Date(timeIntervalSince1970: sqlite3_column_double(statement, index))
    }
  }

  private func prepare(_ sql: String, _ values: [Value]) async -> OpaquePointer? {
    guard let connection = await DatabaseService.shared.connection(),
      let db = connection.opaquePointer
    else { return nil }
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
      print("AssistantRepository: \(String(cString: sqlite3_errmsg(db)))")
      sqlite3_finalize(statement)
      return nil
    }
    for (offset, value) in values.enumerated() {
      let index = Int32(offset + 1)
      switch value {
      case .text(let text?):
        sqlite3_bind_text(statement, index, (text as NSString).utf8String, -1, SQLITE_TRANSIENT)
      case .date(let date?):
        sqlite3_bind_double(statement, index, date.timeIntervalSince1970)
      case .int(let number):
        sqlite3_bind_int64(statement, index, Int64(number))
      case .text(nil), .date(nil):
        sqlite3_bind_null(statement, index)
      }
    }
    return statement
  }

  private func execute(_ sql: String, _ values: [Value]) async -> Bool {
    guard let statement = await prepare(sql, values) else { return false }
    defer { sqlite3_finalize(statement) }
    return sqlite3_step(statement) == SQLITE_DONE
  }

  private func query<T>(_ sql: String, _ values: [Value], map: (Row) -> T?) async -> [T] {
    guard let statement = await prepare(sql, values) else { return [] }
    defer { sqlite3_finalize(statement) }
    var rows: [T] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      if let row = map(Row(statement: statement)) { rows.append(row) }
    }
    return rows
  }
}
