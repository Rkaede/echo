import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Stores what each request cost (`api_costs`), one row per request, so retries, fallbacks,
/// drafts and agents count as well as the dictations in History.
@MainActor
final class CostRepository {
  static let shared = CostRepository()

  private init() {}

  /// Saves in the background while History is on. Safe to call from any request.
  @Sendable nonisolated static func record(_ cost: APICost) {
    Task { @MainActor in
      guard SettingsManager.shared.enableHistory else { return }
      await shared.save(cost)
    }
  }

  func save(_ cost: APICost) async {
    guard let db = await DatabaseService.shared.connection()?.opaquePointer else { return }
    if !Self.insert([cost], into: db) {
      log("Could not save a request's cost", category: "CostRepository", level: .warning)
    }
  }

  /// Also used by the migration that estimates earlier dictations.
  @discardableResult
  nonisolated static func insert(_ costs: [APICost], into db: OpaquePointer) -> Bool {
    let sql = """
      INSERT INTO api_costs (timestamp, history_id, purpose, provider, model, cost, source)
      VALUES (?, ?, ?, ?, ?, ?, ?);
      """
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return false }
    defer { sqlite3_finalize(statement) }
    for cost in costs {
      sqlite3_reset(statement)
      sqlite3_bind_double(statement, 1, cost.timestamp.timeIntervalSince1970)
      if let id = cost.historyID?.uuidString {
        sqlite3_bind_text(statement, 2, id, -1, SQLITE_TRANSIENT)
      } else {
        sqlite3_bind_null(statement, 2)
      }
      sqlite3_bind_text(statement, 3, cost.purpose.rawValue, -1, SQLITE_TRANSIENT)
      sqlite3_bind_text(statement, 4, cost.provider, -1, SQLITE_TRANSIENT)
      sqlite3_bind_text(statement, 5, cost.model, -1, SQLITE_TRANSIENT)
      sqlite3_bind_double(statement, 6, cost.cost)
      sqlite3_bind_text(statement, 7, cost.source.rawValue, -1, SQLITE_TRANSIENT)
      guard sqlite3_step(statement) == SQLITE_DONE else { return false }
    }
    return true
  }

  /// Every cost since a date, oldest first.
  func costs(since: Date?) async -> [APICost] {
    await costs(where: "timestamp >= ?") {
      sqlite3_bind_double($0, 1, since?.timeIntervalSince1970 ?? 0)
    }
  }

  /// What was spent on one History row.
  func costs(historyID: UUID) async -> [APICost] {
    await costs(where: "history_id = ?") {
      sqlite3_bind_text($0, 1, historyID.uuidString, -1, SQLITE_TRANSIENT)
    }
  }

  private func costs(
    where filter: String, bind: (OpaquePointer?) -> Void
  ) async -> [APICost] {
    guard let db = await DatabaseService.shared.connection()?.opaquePointer else { return [] }
    let sql = """
      SELECT timestamp, history_id, purpose, provider, model, cost, source FROM api_costs
      WHERE \(filter) ORDER BY timestamp;
      """
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
    defer { sqlite3_finalize(statement) }
    bind(statement)
    func text(_ index: Int32) -> String {
      sqlite3_column_text(statement, index).map { String(cString: $0) } ?? ""
    }
    var costs: [APICost] = []
    while sqlite3_step(statement) == SQLITE_ROW {
      guard let purpose = CostPurpose(rawValue: text(2)), let source = CostSource(rawValue: text(6))
      else { continue }
      costs.append(
        APICost(
          timestamp: Date(timeIntervalSince1970: sqlite3_column_double(statement, 0)),
          historyID: UUID(uuidString: text(1)), purpose: purpose, provider: text(3), model: text(4),
          cost: sqlite3_column_double(statement, 5), source: source))
    }
    return costs
  }
}
