import Foundation
import SQLite3

// Sendable wrapper for database operations
struct DatabaseConnection: @unchecked Sendable {
    private let pointer: OpaquePointer?
    
    init?(_ pointer: OpaquePointer?) {
        self.pointer = pointer
    }
    
    var opaquePointer: OpaquePointer? {
        return pointer
    }
}

actor DatabaseService {
    static let shared = DatabaseService()

    private var db: OpaquePointer?
    private var dbPath: String = ""

    private init() {
        Task {
            await initialize()
        }
    }

    deinit {
        if db != nil {
            sqlite3_close(db)
        }
    }

    // MARK: - Public API

    nonisolated func connection() async -> DatabaseConnection? {
        await ensureInitialized()
        return await getConnection()
    }
    
    private func getConnection() async -> DatabaseConnection? {
        return DatabaseConnection(db)
    }
    
    private func ensureInitialized() async {
        if await getConnection() == nil {
            await initialize()
        }
    }

    /// Returns the database file path, ensuring initialization has occurred.
    func databasePath() async -> String {
        if db == nil && dbPath.isEmpty {
            await initialize()
        }
        return dbPath
    }

    func inTransaction<T>(_ block: (OpaquePointer) throws -> T) rethrows -> T? {
        guard let db = db else { return nil }
        sqlite3_exec(db, "BEGIN IMMEDIATE TRANSACTION;", nil, nil, nil)
        do {
            let result = try block(db)
            sqlite3_exec(db, "COMMIT;", nil, nil, nil)
            return result
        } catch {
            sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return nil
        }
    }

    // MARK: - Initialization & Migrations

    private func initialize() async {
        setupPathsAndMigrateIfNeeded()
        openDatabase()
        runMigrations()
    }

    private func setupPathsAndMigrateIfNeeded() {
        let appSupportPath = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let echoDirectory = appSupportPath.appendingPathComponent("Echo")

        // Ensure directory exists
        do {
            try FileManager.default.createDirectory(at: echoDirectory, withIntermediateDirectories: true, attributes: nil)
        } catch {
            print("DatabaseService: Failed to create Application Support directory: \(error)")
        }

        let unified = echoDirectory.appendingPathComponent("echo.sqlite")
        let legacy = echoDirectory.appendingPathComponent("echo_history.sqlite")

        // If unified DB doesn't exist but legacy does, move it
        if !FileManager.default.fileExists(atPath: unified.path),
           FileManager.default.fileExists(atPath: legacy.path) {
            do {
                try FileManager.default.moveItem(at: legacy, to: unified)
                print("DatabaseService: Migrated legacy database to echo.sqlite")
            } catch {
                print("DatabaseService: Failed to migrate legacy DB: \(error)")
            }
        }

        dbPath = unified.path
    }

    private func openDatabase() {
        // The history, profile, cost and assistant repositories are separate actors that share this
        // connection, and macOS's SQLite does not lock a connection unless asked to.
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        if sqlite3_open_v2(dbPath, &db, flags, nil) == SQLITE_OK {
            print("DatabaseService: Opened database at \(dbPath)")
        } else {
            print("DatabaseService: Unable to open database: \(String(cString: sqlite3_errmsg(db)))")
        }
    }

    private func currentUserVersion() -> Int32 {
        guard let db = db else { return 0 }
        var stmt: OpaquePointer?
        var version: Int32 = 0
        if sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                version = sqlite3_column_int(stmt, 0)
            }
        }
        sqlite3_finalize(stmt)
        return version
    }

    private func setUserVersion(_ version: Int32) {
        guard let db = db else { return }
        let sql = "PRAGMA user_version = \(version);"
        sqlite3_exec(db, sql, nil, nil, nil)
    }

    private func runMigrations() {
        guard let db = db else { return }
        var version = currentUserVersion()

        if version < 1 {
            // v1: Create profiles table and indices
            let createProfilesSQL = """
            CREATE TABLE IF NOT EXISTS profiles (
              id TEXT PRIMARY KEY,
              title TEXT NOT NULL,
              is_default INTEGER NOT NULL CHECK (is_default IN (0,1)),
              is_enabled INTEGER NOT NULL CHECK (is_enabled IN (0,1)) DEFAULT 1,
              shortcut TEXT,
              transcription_model TEXT NOT NULL,
              post_processing_enabled INTEGER NOT NULL CHECK (post_processing_enabled IN (0,1)),
              post_processing_prompt TEXT NOT NULL,
              post_processing_model TEXT NOT NULL,
              icon_name TEXT,
              icon_color TEXT,
              created_at REAL NOT NULL,
              updated_at REAL NOT NULL
            );
            """
            _ = sqlite3_exec(db, createProfilesSQL, nil, nil, nil)

            let idxTitle = "CREATE UNIQUE INDEX IF NOT EXISTS idx_profiles_title_ci ON profiles(LOWER(title));"
            _ = sqlite3_exec(db, idxTitle, nil, nil, nil)

            let idxShortcut = "CREATE UNIQUE INDEX IF NOT EXISTS idx_profiles_shortcut ON profiles(shortcut) WHERE shortcut IS NOT NULL;"
            _ = sqlite3_exec(db, idxShortcut, nil, nil, nil)

            let idxDefault = "CREATE UNIQUE INDEX IF NOT EXISTS idx_profiles_one_default ON profiles(is_default) WHERE is_default = 1;"
            _ = sqlite3_exec(db, idxDefault, nil, nil, nil)

            version = 1
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v1 (profiles)")
        }

        if version < 2 {
            // v2: Create profile_apps table and indices
            let createAppsSQL = """
            CREATE TABLE IF NOT EXISTS profile_apps (
              profile_id TEXT NOT NULL,
              app_bundle_id TEXT NOT NULL,
              app_name TEXT NOT NULL,
              created_at REAL NOT NULL,
              PRIMARY KEY (profile_id, app_bundle_id)
            );
            """
            _ = sqlite3_exec(db, createAppsSQL, nil, nil, nil)

            let idxBundleUnique = "CREATE UNIQUE INDEX IF NOT EXISTS idx_profile_apps_bundle_unique ON profile_apps(app_bundle_id);"
            _ = sqlite3_exec(db, idxBundleUnique, nil, nil, nil)

            let idxProfile = "CREATE INDEX IF NOT EXISTS idx_profile_apps_profile ON profile_apps(profile_id);"
            _ = sqlite3_exec(db, idxProfile, nil, nil, nil)

            version = 2
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v2 (profile_apps)")
        }

        if version < 3 {
            var columnExists = false
            var infoStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "PRAGMA table_info(profiles);", -1, &infoStmt, nil) == SQLITE_OK {
                while sqlite3_step(infoStmt) == SQLITE_ROW {
                    if let namePtr = sqlite3_column_text(infoStmt, 1) {
                        let name = String(cString: namePtr)
                        if name == "post_processing_model" {
                            columnExists = true
                            break
                        }
                    }
                }
            }
            sqlite3_finalize(infoStmt)

            if !columnExists {
                let addColumnSQL = "ALTER TABLE profiles ADD COLUMN post_processing_model TEXT;"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }

            let defaultModel = PostProcessingModelOption.defaultOptionValue.replacingOccurrences(of: "'", with: "''")
            let updateSQL = "UPDATE profiles SET post_processing_model = COALESCE(post_processing_model, '\(defaultModel)');"
            _ = sqlite3_exec(db, updateSQL, nil, nil, nil)

            version = 3
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v3 (post-processing model)")
        }

        if version < 4 {
            var columnExists = false
            var infoStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "PRAGMA table_info(profiles);", -1, &infoStmt, nil) == SQLITE_OK {
                while sqlite3_step(infoStmt) == SQLITE_ROW {
                    if let namePtr = sqlite3_column_text(infoStmt, 1) {
                        let name = String(cString: namePtr)
                        if name == "is_enabled" {
                            columnExists = true
                            break
                        }
                    }
                }
            }
            sqlite3_finalize(infoStmt)

            if !columnExists {
                let addColumnSQL = "ALTER TABLE profiles ADD COLUMN is_enabled INTEGER NOT NULL DEFAULT 1;"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }

            let normalizeSQL = "UPDATE profiles SET is_enabled = COALESCE(is_enabled, 1);"
            _ = sqlite3_exec(db, normalizeSQL, nil, nil, nil)

            version = 4
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v4 (profile enable flag)")
        }

        if version < 5 {
            // v5: Add error tracking columns to transcription_history table
            var didFailExists = false
            var errorMessageExists = false
            var errorCategoryExists = false

            var infoStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "PRAGMA table_info(transcription_history);", -1, &infoStmt, nil) == SQLITE_OK {
                while sqlite3_step(infoStmt) == SQLITE_ROW {
                    if let namePtr = sqlite3_column_text(infoStmt, 1) {
                        let name = String(cString: namePtr)
                        if name == "did_fail" {
                            didFailExists = true
                        } else if name == "error_message" {
                            errorMessageExists = true
                        } else if name == "error_category" {
                            errorCategoryExists = true
                        }
                    }
                }
            }
            sqlite3_finalize(infoStmt)

            if !didFailExists {
                let addColumnSQL = "ALTER TABLE transcription_history ADD COLUMN did_fail INTEGER NOT NULL DEFAULT 0;"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }

            if !errorMessageExists {
                let addColumnSQL = "ALTER TABLE transcription_history ADD COLUMN error_message TEXT;"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }

            if !errorCategoryExists {
                let addColumnSQL = "ALTER TABLE transcription_history ADD COLUMN error_category TEXT;"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }

            version = 5
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v5 (error tracking)")
        }

        if version < 6 {
            // v6: Create transcription_history table and FTS5 support
            let createTableSQL = """
            CREATE TABLE IF NOT EXISTS transcription_history(
                id TEXT PRIMARY KEY,
                timestamp REAL NOT NULL,
                transcribed_text TEXT NOT NULL,
                duration REAL NOT NULL,
                audio_file_reference TEXT,
                language_detected TEXT,
                model_used TEXT NOT NULL,
                word_count INTEGER NOT NULL,
                application_context TEXT,
                upload_time REAL NOT NULL,
                groq_processing_time REAL NOT NULL,
                total_transcription_time REAL NOT NULL,
                confidence REAL,
                did_fail INTEGER NOT NULL DEFAULT 0,
                error_message TEXT,
                error_category TEXT,
                pure_upload_time REAL NOT NULL DEFAULT 0,
                download_time REAL NOT NULL DEFAULT 0,
                total_network_time REAL NOT NULL DEFAULT 0
            );
            """
            _ = sqlite3_exec(db, createTableSQL, nil, nil, nil)

            let createIndexSQL = "CREATE INDEX IF NOT EXISTS idx_timestamp ON transcription_history(timestamp DESC);"
            _ = sqlite3_exec(db, createIndexSQL, nil, nil, nil)

            let createTextIndexSQL = "CREATE INDEX IF NOT EXISTS idx_text ON transcription_history(transcribed_text);"
            _ = sqlite3_exec(db, createTextIndexSQL, nil, nil, nil)

            // Create FTS5 virtual table for full-text search
            let createFTSSQL = """
            CREATE VIRTUAL TABLE IF NOT EXISTS transcription_fts USING fts5(
                transcribed_text,
                application_context,
                content='transcription_history',
                content_rowid='rowid'
            );
            """
            if sqlite3_exec(db, createFTSSQL, nil, nil, nil) == SQLITE_OK {
                print("DatabaseService: FTS5 table created successfully")
            } else {
                print("DatabaseService: FTS5 table could not be created: \(String(cString: sqlite3_errmsg(db)))")
            }

            // Create triggers to keep FTS table in sync
            let createTriggers = """
            CREATE TRIGGER IF NOT EXISTS transcription_fts_insert AFTER INSERT ON transcription_history BEGIN
                INSERT INTO transcription_fts(rowid, transcribed_text, application_context)
                VALUES (new.rowid, new.transcribed_text, new.application_context);
            END;

            CREATE TRIGGER IF NOT EXISTS transcription_fts_delete AFTER DELETE ON transcription_history BEGIN
                INSERT INTO transcription_fts(transcription_fts, rowid, transcribed_text, application_context)
                VALUES('delete', old.rowid, old.transcribed_text, old.application_context);
            END;

            CREATE TRIGGER IF NOT EXISTS transcription_fts_update AFTER UPDATE ON transcription_history BEGIN
                INSERT INTO transcription_fts(transcription_fts, rowid, transcribed_text, application_context)
                VALUES('delete', old.rowid, old.transcribed_text, old.application_context);
                INSERT INTO transcription_fts(rowid, transcribed_text, application_context)
                VALUES (new.rowid, new.transcribed_text, new.application_context);
            END;
            """
            if sqlite3_exec(db, createTriggers, nil, nil, nil) == SQLITE_OK {
                print("DatabaseService: FTS5 triggers created successfully")
            } else {
                print("DatabaseService: FTS5 triggers could not be created: \(String(cString: sqlite3_errmsg(db)))")
            }

            // Populate FTS table with existing data if it's empty
            let checkFTSSQL = "SELECT COUNT(*) FROM transcription_fts;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, checkFTSSQL, -1, &stmt, nil) == SQLITE_OK,
               sqlite3_step(stmt) == SQLITE_ROW {
                let ftsCount = sqlite3_column_int(stmt, 0)
                if ftsCount == 0 {
                    let rebuildFTSSQL = "INSERT INTO transcription_fts(transcription_fts) VALUES('rebuild');"
                    if sqlite3_exec(db, rebuildFTSSQL, nil, nil, nil) == SQLITE_OK {
                        print("DatabaseService: FTS5 table populated with existing data")
                    } else {
                        print("DatabaseService: Failed to populate FTS5 table: \(String(cString: sqlite3_errmsg(db)))")
                    }
                }
            }
            sqlite3_finalize(stmt)

            version = 6
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v6 (transcription history)")
        }

        if version < 7 {
            // v7: Add network timing columns to transcription_history table
            var pureUploadTimeExists = false
            var downloadTimeExists = false
            var totalNetworkTimeExists = false

            var infoStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, "PRAGMA table_info(transcription_history);", -1, &infoStmt, nil) == SQLITE_OK {
                while sqlite3_step(infoStmt) == SQLITE_ROW {
                    if let namePtr = sqlite3_column_text(infoStmt, 1) {
                        let name = String(cString: namePtr)
                        if name == "pure_upload_time" {
                            pureUploadTimeExists = true
                        } else if name == "download_time" {
                            downloadTimeExists = true
                        } else if name == "total_network_time" {
                            totalNetworkTimeExists = true
                        }
                    }
                }
            }
            sqlite3_finalize(infoStmt)

            if !pureUploadTimeExists {
                let addColumnSQL = "ALTER TABLE transcription_history ADD COLUMN pure_upload_time REAL NOT NULL DEFAULT 0;"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }

            if !downloadTimeExists {
                let addColumnSQL = "ALTER TABLE transcription_history ADD COLUMN download_time REAL NOT NULL DEFAULT 0;"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }

            if !totalNetworkTimeExists {
                let addColumnSQL = "ALTER TABLE transcription_history ADD COLUMN total_network_time REAL NOT NULL DEFAULT 0;"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }

            version = 7
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v7 (network timing fields)")
        }

        if version < 8 {
            // v8: Keep the cleaned text, profile and clean-up model with each dictation, so the
            // clean-up can be compared with the raw transcript. Also move profiles still on an
            // old default prompt to the current one.
            let existing = columnNames(of: "transcription_history")
            for column in ["profile_id", "post_processed_text", "post_processing_model"]
            where !existing.contains(column) {
                let addColumnSQL = "ALTER TABLE transcription_history ADD COLUMN \(column) TEXT;"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }
            upgradeLegacyDefaultPrompts()

            version = 8
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v8 (post-processing history)")
        }

        if version < 9 {
            // v9: What Statistics needs and nothing recorded before: the model the profile asked
            // for (so a fallback shows), how long clean-up took, and whether it failed. Failed
            // dictations are also saved from this version, with did_fail = 1 and no text.
            let existing = columnNames(of: "transcription_history")
            let columns = [
                ("requested_model", "TEXT"),
                ("post_processing_time", "REAL"),
                ("post_processing_failed", "INTEGER NOT NULL DEFAULT 0"),
            ]
            for (column, type) in columns where !existing.contains(column) {
                let addColumnSQL = "ALTER TABLE transcription_history ADD COLUMN \(column) \(type);"
                _ = sqlite3_exec(db, addColumnSQL, nil, nil, nil)
            }

            version = 9
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v9 (statistics)")
        }

        if version < 10 {
            // v10: What the assistant features need. Profiles gain a mode (dictate or write for
            // me), whether to read the screen, a hint for picking the profile from the screen,
            // whether Echo may tune the prompt, and instructions for the writing mode. Each dictation gains its kind, the text the
            // user ended up with after editing what Echo pasted, and what was on screen. Two
            // new tables keep prompt tuning runs and spoken agent tasks.
            let profileColumns = [
                ("mode", "TEXT NOT NULL DEFAULT 'dictate'"),
                ("uses_screen_context", "INTEGER NOT NULL DEFAULT 0"),
                ("routing_hint", "TEXT NOT NULL DEFAULT ''"),
                ("auto_tune", "INTEGER NOT NULL DEFAULT 0"),
                ("compose_instructions", "TEXT NOT NULL DEFAULT ''"),
            ]
            let existingProfileColumns = columnNames(of: "profiles")
            for (column, type) in profileColumns where !existingProfileColumns.contains(column) {
                _ = sqlite3_exec(db, "ALTER TABLE profiles ADD COLUMN \(column) \(type);", nil, nil, nil)
            }

            let historyColumns = [
                ("kind", "TEXT NOT NULL DEFAULT 'dictation'"),
                ("final_text", "TEXT"),
                ("edit_outcome", "TEXT"),
                ("screen_context", "TEXT"),
            ]
            let existingHistoryColumns = columnNames(of: "transcription_history")
            for (column, type) in historyColumns where !existingHistoryColumns.contains(column) {
                _ = sqlite3_exec(
                    db, "ALTER TABLE transcription_history ADD COLUMN \(column) \(type);", nil, nil, nil)
            }

            let createTables = """
            CREATE TABLE IF NOT EXISTS prompt_tuning_runs (
              id TEXT PRIMARY KEY,
              profile_id TEXT NOT NULL,
              started_at REAL NOT NULL,
              finished_at REAL,
              outcome TEXT NOT NULL,
              example_count INTEGER NOT NULL DEFAULT 0,
              correction_count INTEGER NOT NULL DEFAULT 0,
              scored_words INTEGER NOT NULL DEFAULT 0,
              baseline_errors INTEGER NOT NULL DEFAULT 0,
              candidate_errors INTEGER NOT NULL DEFAULT 0,
              old_prompt TEXT NOT NULL,
              new_prompt TEXT,
              summary TEXT,
              vocabulary TEXT,
              message TEXT,
              reverted_at REAL
            );
            CREATE INDEX IF NOT EXISTS idx_tuning_runs_profile
              ON prompt_tuning_runs(profile_id, started_at DESC);

            CREATE TABLE IF NOT EXISTS agent_tasks (
              id TEXT PRIMARY KEY,
              created_at REAL NOT NULL,
              finished_at REAL,
              request TEXT NOT NULL,
              status TEXT NOT NULL,
              result TEXT,
              steps TEXT,
              application_context TEXT,
              model TEXT
            );
            CREATE INDEX IF NOT EXISTS idx_agent_tasks_created ON agent_tasks(created_at DESC);
            """
            _ = sqlite3_exec(db, createTables, nil, nil, nil)

            version = 10
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v10 (assistant)")
        }

        if version < 11 {
            // v11: What a dictation felt like to wait for. Shortcut to mic ready and to the first
            // recorded audio, stop shortcut to paste posted, whether the mic was wireless, whether
            // the upload reused a connection, how the words were transcribed (batch, live, or live
            // abandoned for batch), and each stage's time as JSON. All nullable: rows from before
            // stay unknown rather than zero. Profiles gain an opt-in live transcription model.
            let historyColumns = [
                ("mic_ready_latency", "REAL"),
                ("first_audio_latency", "REAL"),
                ("stop_to_paste_latency", "REAL"),
                ("input_wireless", "INTEGER"),
                ("connection_reused", "INTEGER"),
                ("transcription_path", "TEXT"),
                ("latency_stages", "TEXT"),
            ]
            let existingHistoryColumns = columnNames(of: "transcription_history")
            for (column, type) in historyColumns where !existingHistoryColumns.contains(column) {
                _ = sqlite3_exec(
                    db, "ALTER TABLE transcription_history ADD COLUMN \(column) \(type);", nil, nil, nil)
            }
            if !columnNames(of: "profiles").contains("live_transcription") {
                _ = sqlite3_exec(
                    db, "ALTER TABLE profiles ADD COLUMN live_transcription TEXT NOT NULL DEFAULT '';",
                    nil, nil, nil)
            }

            version = 11
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v11 (latency)")
        }

        if version < 12 {
            // v12: A "Write for me" profile can pick its own writing model. Empty follows the
            // model in Settings, as every profile did before.
            if !columnNames(of: "profiles").contains("writing_model") {
                _ = sqlite3_exec(
                    db, "ALTER TABLE profiles ADD COLUMN writing_model TEXT NOT NULL DEFAULT '';",
                    nil, nil, nil)
            }

            version = 12
            setUserVersion(version)
            print("DatabaseService: Migrated to schema v12 (writing model)")
        }

        if version < 13 {
            // v13: What each request cost, in US dollars, one row per request. No text is kept.
            // `source` says whether the provider reported it, or Echo worked it out from the usage
            // and list price, or estimated it later. Dictations already in History are estimated
            // here, so costs do not start from zero.
            let createCosts = """
            CREATE TABLE IF NOT EXISTS api_costs (
              id INTEGER PRIMARY KEY,
              timestamp REAL NOT NULL,
              history_id TEXT,
              purpose TEXT NOT NULL,
              provider TEXT NOT NULL,
              model TEXT NOT NULL,
              cost REAL NOT NULL,
              source TEXT NOT NULL
            );
            CREATE INDEX IF NOT EXISTS idx_api_costs_timestamp ON api_costs(timestamp);
            CREATE INDEX IF NOT EXISTS idx_api_costs_history ON api_costs(history_id);
            """
            if sqlite3_exec(db, createCosts, nil, nil, nil) == SQLITE_OK {
                estimateEarlierCosts()

                version = 13
                setUserVersion(version)
                print("DatabaseService: Migrated to schema v13 (costs)")
            } else {
                print("DatabaseService: Failed to create the costs table: \(String(cString: sqlite3_errmsg(db)))")
            }
        }
    }

    /// Fills `api_costs` from the dictations already in History. Failed ones are left out: they
    /// were probably not charged for.
    private func estimateEarlierCosts() {
        let selectSQL = """
        SELECT id, timestamp, kind, duration, model_used, LENGTH(transcribed_text),
               post_processing_model, LENGTH(post_processed_text)
        FROM transcription_history WHERE did_fail = 0;
        """
        _ = inTransaction { db in
            var costs: [APICost] = []
            var select: OpaquePointer?
            if sqlite3_prepare_v2(db, selectSQL, -1, &select, nil) == SQLITE_OK {
                func text(_ index: Int32) -> String? {
                    sqlite3_column_text(select, index).map { String(cString: $0) }
                }
                while sqlite3_step(select) == SQLITE_ROW {
                    guard let id = text(0).flatMap(UUID.init(uuidString:)) else { continue }
                    let estimate = CostEstimate(
                        historyID: id,
                        timestamp: Date(timeIntervalSince1970: sqlite3_column_double(select, 1)),
                        kind: text(2).flatMap(HistoryKind.init(rawValue:)) ?? .dictation,
                        duration: sqlite3_column_double(select, 3),
                        transcriptionModel: text(4) ?? "",
                        transcriptCharacters: Int(sqlite3_column_int(select, 5)),
                        cleanupModel: text(6),
                        cleanedCharacters: sqlite3_column_type(select, 7) == SQLITE_NULL
                            ? nil : Int(sqlite3_column_int(select, 7)))
                    costs += estimate.costs
                }
            }
            sqlite3_finalize(select)
            // A run that stopped before the version was saved must not be counted twice.
            sqlite3_exec(db, "DELETE FROM api_costs;", nil, nil, nil)
            CostRepository.insert(costs, into: db)
        }
    }

    private func columnNames(of table: String) -> Set<String> {
        guard let db = db else { return [] }
        var names = Set<String>()
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let namePtr = sqlite3_column_text(stmt, 1) {
                    names.insert(String(cString: namePtr))
                }
            }
        }
        sqlite3_finalize(stmt)
        return names
    }

    /// Replaces unedited old default prompts with the current default. Prompts the user wrote
    /// are left alone.
    private func upgradeLegacyDefaultPrompts() {
        guard let db = db else { return }
        var upgrades: [(id: String, prompt: String)] = []
        var select: OpaquePointer?
        if sqlite3_prepare_v2(db, "SELECT id, post_processing_prompt FROM profiles;", -1, &select, nil) == SQLITE_OK {
            while sqlite3_step(select) == SQLITE_ROW {
                guard let idPtr = sqlite3_column_text(select, 0),
                      let promptPtr = sqlite3_column_text(select, 1),
                      let upgraded = PostProcessingPrompt.upgradedDefault(for: String(cString: promptPtr))
                else { continue }
                upgrades.append((String(cString: idPtr), upgraded))
            }
        }
        sqlite3_finalize(select)

        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for upgrade in upgrades {
            var update: OpaquePointer?
            let sql = "UPDATE profiles SET post_processing_prompt = ?, updated_at = ? WHERE id = ?;"
            if sqlite3_prepare_v2(db, sql, -1, &update, nil) == SQLITE_OK {
                sqlite3_bind_text(update, 1, upgrade.prompt, -1, transient)
                sqlite3_bind_double(update, 2, Date().timeIntervalSince1970)
                sqlite3_bind_text(update, 3, upgrade.id, -1, transient)
                _ = sqlite3_step(update)
            }
            sqlite3_finalize(update)
        }
        if !upgrades.isEmpty {
            print("DatabaseService: Upgraded \(upgrades.count) profile(s) to the current default prompt")
        }
    }
}
