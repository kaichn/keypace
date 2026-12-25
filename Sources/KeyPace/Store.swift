import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite database in ~/Library/Application Support/KeyPace/keypace.sqlite
final class Store {
    private var db: OpaquePointer?
    let url: URL
    /// Where a damaged database was moved, when a new one had to be started.
    private(set) var damagedCopy: URL?

    init(url: URL = AppPaths.dataDir.appendingPathComponent("keypace.sqlite")) {
        self.url = url
        open()
        exec("PRAGMA journal_mode=WAL;")
        let code = sqlite3_errcode(db)
        if code == SQLITE_NOTADB || code == SQLITE_CORRUPT {
            sqlite3_close(db)
            damagedCopy = moveAside()
            open()
            exec("PRAGMA journal_mode=WAL;")
        }
        exec("""
        CREATE TABLE IF NOT EXISTS sessions (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            start REAL NOT NULL,
            end REAL NOT NULL,
            app_bundle TEXT NOT NULL,
            app_name TEXT NOT NULL,
            chars INTEGER NOT NULL,
            backspaces INTEGER NOT NULL,
            active_seconds REAL NOT NULL,
            peak_wpm REAL NOT NULL
        );
        CREATE INDEX IF NOT EXISTS sessions_start ON sessions(start);
        """)
        correctOldSpeeds()
    }

    private func open() {
        if sqlite3_open(url.path, &db) != SQLITE_OK {
            NSLog("KeyPace: cannot open database at \(url.path)")
        }
        sqlite3_busy_timeout(db, 2000)  // wait for another program instead of failing at once
    }

    private func moveAside() -> URL {
        let suffix = ".damaged-\(Int(Date().timeIntervalSince1970))"
        for part in ["", "-wal", "-shm"] {
            try? FileManager.default.moveItem(atPath: url.path + part, toPath: url.path + suffix + part)
        }
        return URL(fileURLWithPath: url.path + suffix)
    }

    /// Up to 1.0.3 the first key after each pause counted without any time, so choppy typing read
    /// too fast. Those sessions didn't record their pauses, so this estimates them from the idle
    /// time: about 6 s per pause (measured on real history). At most one key in ten is treated as
    /// following a pause, because pooled bursts can span hours.
    private func correctOldSpeeds() {
        guard int("PRAGMA user_version;") == 0 else { return }
        if int("SELECT count(*) FROM sessions;") ?? 0 > 0 {
            let backup = url.path + ".before-speed-fix-\(Int(Date().timeIntervalSince1970))"
            guard exec("VACUUM INTO '\(backup.replacingOccurrences(of: "'", with: "''"))';") else { return }
        }
        let done = exec("""
        BEGIN IMMEDIATE;
        UPDATE sessions SET
            active_seconds = active_seconds * f.factor,
            peak_wpm = CASE WHEN peak_wpm <= f.wpm + 0.01 THEN peak_wpm / f.factor ELSE peak_wpm END
        FROM (
            SELECT id AS sid, max(0, chars - backspaces) * 12.0 / active_seconds AS wpm,
                keys / (keys - min(1 + max(0, end - start - active_seconds) / 6.0, keys / 10.0)) AS factor
            FROM (SELECT *, (chars + backspaces) * 1.0 AS keys FROM sessions)
            WHERE keys > 0 AND active_seconds > 0
        ) AS f WHERE id = f.sid;
        PRAGMA user_version = 1;
        COMMIT;
        """)
        if !done { exec("ROLLBACK;") }
    }

    private func int(_ sql: String) -> Int? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW ? Int(sqlite3_column_int64(stmt, 0)) : nil
    }

    deinit { sqlite3_close(db) }

    @discardableResult
    private func exec(_ sql: String) -> Bool {
        var err: UnsafeMutablePointer<CChar>?
        let ok = sqlite3_exec(db, sql, nil, nil, &err) == SQLITE_OK
        if let err {
            NSLog("KeyPace SQL error: \(String(cString: err))")
            sqlite3_free(err)
        }
        return ok
    }

    /// The new row's id, or 0 when the session could not be saved.
    func insert(_ s: TypingSession) -> Int64 {
        let sql = """
        INSERT INTO sessions (start, end, app_bundle, app_name, chars, backspaces, active_seconds, peak_wpm)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return 0 }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_double(stmt, 1, s.start.timeIntervalSince1970)
        sqlite3_bind_double(stmt, 2, s.end.timeIntervalSince1970)
        sqlite3_bind_text(stmt, 3, s.appBundleID, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(stmt, 4, s.appName, -1, SQLITE_TRANSIENT)
        sqlite3_bind_int64(stmt, 5, Int64(s.chars))
        sqlite3_bind_int64(stmt, 6, Int64(s.backspaces))
        sqlite3_bind_double(stmt, 7, s.activeSeconds)
        sqlite3_bind_double(stmt, 8, s.peakWPM)
        guard sqlite3_step(stmt) == SQLITE_DONE else { return 0 }
        return sqlite3_last_insert_rowid(db)
    }

    func all() -> [TypingSession] {
        var stmt: OpaquePointer?
        let sql = "SELECT id, start, end, app_bundle, app_name, chars, backspaces, active_seconds, peak_wpm FROM sessions ORDER BY start;"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(stmt) }
        var out: [TypingSession] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            out.append(TypingSession(
                id: sqlite3_column_int64(stmt, 0),
                start: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                end: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                appBundleID: String(cString: sqlite3_column_text(stmt, 3)),
                appName: String(cString: sqlite3_column_text(stmt, 4)),
                chars: Int(sqlite3_column_int64(stmt, 5)),
                backspaces: Int(sqlite3_column_int64(stmt, 6)),
                activeSeconds: sqlite3_column_double(stmt, 7),
                peakWPM: sqlite3_column_double(stmt, 8)
            ))
        }
        return out
    }

    func delete(ids: Set<Int64>) -> Bool {
        ids.isEmpty || exec("DELETE FROM sessions WHERE id IN (\(ids.map(String.init).joined(separator: ",")));")
    }

    func deleteAll() -> Bool { exec("DELETE FROM sessions;") }
}
