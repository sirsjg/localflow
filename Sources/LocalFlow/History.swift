import Foundation
import SQLite3

struct HistoryEntry {
    let id: Int64
    let createdAt: Date
    let appName: String
    let mode: String
    let raw: String
    let text: String
}

/// Local log of everything dictated, in history.sqlite next to the config.
final class History {
    private var db: OpaquePointer?
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init() {
        let path = Config.supportDir.appendingPathComponent("history.sqlite").path
        guard sqlite3_open(path, &db) == SQLITE_OK else { db = nil; return }
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS entries (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                created_at REAL NOT NULL,
                app_bundle TEXT, app_name TEXT,
                mode TEXT NOT NULL,
                raw TEXT NOT NULL, text TEXT NOT NULL,
                words INTEGER NOT NULL,
                audio_seconds REAL, latency_seconds REAL
            )
            """, nil, nil, nil)
    }

    deinit { sqlite3_close(db) }

    func add(context: AppContext, mode: String, raw: String, text: String, audioSeconds: Double, latencySeconds: Double) {
        var stmt: OpaquePointer?
        let sql = "INSERT INTO entries (created_at, app_bundle, app_name, mode, raw, text, words, audio_seconds, latency_seconds) VALUES (?,?,?,?,?,?,?,?,?)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, Date().timeIntervalSince1970)
        sqlite3_bind_text(stmt, 2, context.bundleID ?? "", -1, transient)
        sqlite3_bind_text(stmt, 3, context.appName, -1, transient)
        sqlite3_bind_text(stmt, 4, mode, -1, transient)
        sqlite3_bind_text(stmt, 5, raw, -1, transient)
        sqlite3_bind_text(stmt, 6, text, -1, transient)
        sqlite3_bind_int(stmt, 7, Int32(text.split(whereSeparator: \.isWhitespace).count))
        sqlite3_bind_double(stmt, 8, audioSeconds)
        sqlite3_bind_double(stmt, 9, latencySeconds)
        sqlite3_step(stmt)
    }

    func recent(limit: Int) -> [HistoryEntry] {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT id, created_at, app_name, mode, raw, text FROM entries ORDER BY id DESC LIMIT ?", -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int(stmt, 1, Int32(limit))
        var rows: [HistoryEntry] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
            rows.append(HistoryEntry(
                id: sqlite3_column_int64(stmt, 0),
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                appName: text(2), mode: text(3), raw: text(4), text: text(5)))
        }
        return rows
    }

    /// Total words and audio seconds over the last `days` days.
    func stats(days: Int) -> (words: Int, seconds: Double) {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT COALESCE(SUM(words),0), COALESCE(SUM(audio_seconds),0) FROM entries WHERE created_at > ?", -1, &stmt, nil) == SQLITE_OK else { return (0, 0) }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, Date().addingTimeInterval(-Double(days) * 86400).timeIntervalSince1970)
        guard sqlite3_step(stmt) == SQLITE_ROW else { return (0, 0) }
        return (Int(sqlite3_column_int64(stmt, 0)), sqlite3_column_double(stmt, 1))
    }
}
