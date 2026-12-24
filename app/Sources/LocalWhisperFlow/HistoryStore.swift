import Foundation
import SQLite3

/// One dictation event, as stored in the dashboard history.
struct HistoryEntry: Identifiable, Hashable {
    let id: Int64
    let date: Date
    let rawText: String
    let cleanedText: String?
    let appName: String?
    let sttSeconds: Double
    let llmSeconds: Double
    let audioPath: String?
    var coachJSON: String?
    var pronJSON: String?
}

/// SQLite-backed history (system libsqlite3 — no external dependencies).
final class HistoryStore {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "lwf.history")
    // SQLITE_TRANSIENT — make sqlite copy bound strings immediately.
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(path: String? = nil) throws {
        let dbPath = path ?? Settings.appSupportDir.appendingPathComponent("history.sqlite").path
        guard sqlite3_open(dbPath, &db) == SQLITE_OK else {
            throw LWFError("Cannot open history DB at \(dbPath)")
        }
        let create = """
        CREATE TABLE IF NOT EXISTS history (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            date REAL NOT NULL,
            raw_text TEXT NOT NULL,
            cleaned_text TEXT,
            app_name TEXT,
            stt_seconds REAL NOT NULL DEFAULT 0,
            llm_seconds REAL NOT NULL DEFAULT 0,
            audio_path TEXT,
            coach_json TEXT
        );
        """
        guard sqlite3_exec(db, create, nil, nil, nil) == SQLITE_OK else {
            throw LWFError("Cannot create history table: \(String(cString: sqlite3_errmsg(db)))")
        }
        // Migration for pre-existing DBs; errors mean the column already exists.
        sqlite3_exec(db, "ALTER TABLE history ADD COLUMN pron_json TEXT;", nil, nil, nil)
        // Seconds between releasing the key and the text appearing: what the user feels.
        sqlite3_exec(db, "ALTER TABLE history ADD COLUMN wait_seconds REAL;", nil, nil, nil)
        sqlite3_busy_timeout(db, 3000)
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    func insert(raw: String, cleaned: String?, appName: String?,
                sttSeconds: Double, llmSeconds: Double, audioPath: String?,
                waitSeconds: Double? = nil) throws -> Int64 {
        try queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            INSERT INTO history (date, raw_text, cleaned_text, app_name, stt_seconds, llm_seconds, audio_path, wait_seconds)
            VALUES (?,?,?,?,?,?,?,?);
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
                throw LWFError("insert prepare failed: \(String(cString: sqlite3_errmsg(db)))")
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
            sqlite3_bind_text(stmt, 2, raw, -1, Self.transient)
            if let cleaned { sqlite3_bind_text(stmt, 3, cleaned, -1, Self.transient) } else { sqlite3_bind_null(stmt, 3) }
            if let appName { sqlite3_bind_text(stmt, 4, appName, -1, Self.transient) } else { sqlite3_bind_null(stmt, 4) }
            sqlite3_bind_double(stmt, 5, sttSeconds)
            sqlite3_bind_double(stmt, 6, llmSeconds)
            if let audioPath { sqlite3_bind_text(stmt, 7, audioPath, -1, Self.transient) } else { sqlite3_bind_null(stmt, 7) }
            if let waitSeconds { sqlite3_bind_double(stmt, 8, waitSeconds) } else { sqlite3_bind_null(stmt, 8) }
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw LWFError("insert failed: \(String(cString: sqlite3_errmsg(db)))")
            }
            return sqlite3_last_insert_rowid(db)
        }
    }

    func updatePron(id: Int64, pronJSON: String) throws {
        try queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE history SET pron_json = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else {
                throw LWFError("updatePron prepare failed")
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, pronJSON, -1, Self.transient)
            sqlite3_bind_int64(stmt, 2, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw LWFError("updatePron failed: \(String(cString: sqlite3_errmsg(db)))")
            }
        }
    }

    func updateCoach(id: Int64, coachJSON: String) throws {
        try queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "UPDATE history SET coach_json = ? WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else {
                throw LWFError("updateCoach prepare failed")
            }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, coachJSON, -1, Self.transient)
            sqlite3_bind_int64(stmt, 2, id)
            guard sqlite3_step(stmt) == SQLITE_DONE else {
                throw LWFError("updateCoach failed: \(String(cString: sqlite3_errmsg(db)))")
            }
        }
    }

    func all(limit: Int = 500) -> [HistoryEntry] {
        queue.sync {
            var stmt: OpaquePointer?
            let sql = """
            SELECT id, date, raw_text, cleaned_text, app_name, stt_seconds, llm_seconds, audio_path, coach_json, pron_json
            FROM history ORDER BY date DESC LIMIT ?;
            """
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(limit))
            var out: [HistoryEntry] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                func text(_ col: Int32) -> String? {
                    sqlite3_column_text(stmt, col).map { String(cString: $0) }
                }
                out.append(HistoryEntry(
                    id: sqlite3_column_int64(stmt, 0),
                    date: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                    rawText: text(2) ?? "",
                    cleanedText: text(3),
                    appName: text(4),
                    sttSeconds: sqlite3_column_double(stmt, 5),
                    llmSeconds: sqlite3_column_double(stmt, 6),
                    audioPath: text(7),
                    coachJSON: text(8),
                    pronJSON: text(9)
                ))
            }
            return out
        }
    }

    func delete(id: Int64) {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "DELETE FROM history WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK else { return }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int64(stmt, 1, id)
            sqlite3_step(stmt)
        }
    }

    /// Median wait (key release → text) over the last `n` timed dictations.
    func medianWait(last n: Int = 30) -> Double? {
        queue.sync {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT wait_seconds FROM history WHERE wait_seconds IS NOT NULL ORDER BY id DESC LIMIT ?;", -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_int(stmt, 1, Int32(n))
            var v: [Double] = []
            while sqlite3_step(stmt) == SQLITE_ROW { v.append(sqlite3_column_double(stmt, 0)) }
            return v.isEmpty ? nil : v.sorted()[v.count / 2]
        }
    }
}
