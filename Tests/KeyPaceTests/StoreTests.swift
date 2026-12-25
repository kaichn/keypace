import Foundation
import SQLite3
import Testing
@testable import KeyPace

private func tempDir() -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("keypace-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}

private func sql(_ url: URL, _ text: String) {
    var db: OpaquePointer?
    sqlite3_open(url.path, &db)
    #expect(sqlite3_exec(db, text, nil, nil, nil) == SQLITE_OK)
    sqlite3_close(db)
}

private func session(chars: Int, active: Double, idle: Double, peak: Double) -> TypingSession {
    TypingSession(start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: active + idle),
                  appBundleID: "a", appName: "A", chars: chars, backspaces: 0, activeSeconds: active, peakWPM: peak)
}

@Suite("Database")
struct StoreTests {
    @Test("Old speeds are corrected once, with a backup")
    func migration() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("t.sqlite")
        do {
            let store = Store(url: url)
            _ = store.insert(session(chars: 100, active: 20, idle: 24, peak: 60))      // 1 + 24/6 = 5 untimed keys
            _ = store.insert(session(chars: 100, active: 20, idle: 9000, peak: 90))    // capped at 10 of 100
        }
        sql(url, "PRAGMA user_version = 0;")                                           // as written by 1.0.3
        for _ in 0..<2 {                                                               // the second open changes nothing
            let all = Store(url: url).all()
            #expect(abs(all[0].wpm - 57) < 0.001 && abs(all[0].peakWPM - 57) < 0.001)
            #expect(abs(all[1].wpm - 54) < 0.001 && all[1].peakWPM == 90)
        }
        let backups = try FileManager.default.contentsOfDirectory(atPath: dir.path).filter { $0.contains("before-speed-fix") }
        #expect(backups.count == 1)
    }

    @Test("A damaged database is kept aside and a new one works")
    func damaged() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("t.sqlite")
        try Data(repeating: 7, count: 8192).write(to: url)
        let store = Store(url: url)
        #expect(try Data(contentsOf: #require(store.damagedCopy)).count == 8192)
        #expect(store.insert(session(chars: 50, active: 10, idle: 0, peak: 60)) != 0)
    }

    @Test("A failed delete is reported")
    func lockedDelete() {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let url = dir.appendingPathComponent("t.sqlite")
        let store = Store(url: url)
        _ = store.insert(session(chars: 50, active: 10, idle: 0, peak: 60))
        var other: OpaquePointer?
        sqlite3_open(url.path, &other)
        sqlite3_exec(other, "BEGIN IMMEDIATE;", nil, nil, nil)
        #expect(!store.deleteAll())
        sqlite3_exec(other, "ROLLBACK;", nil, nil, nil)
        sqlite3_close(other)
        #expect(store.all().count == 1)
        #expect(store.deleteAll() && store.all().isEmpty)
    }

    @Test("Short bursts survive a relaunch")
    func burstsRoundTrip() throws {
        var s = LiveSession(at: 0, appBundleID: "a", appName: "A")
        for i in 0..<20 { s.record(.char, at: Double(i) * 0.2, pauseThreshold: 2) }
        let back = try JSONDecoder().decode(LiveSession.self, from: JSONEncoder().encode(s))
        #expect(back.chars == 20 && back.wpm == s.wpm)
    }
}

@Suite("Remembered game rules")
struct RememberedRulesTests {
    @Test("The last good Game Mode database is used after macOS removes it")
    func remembered() throws {
        let dir = tempDir(); defer { try? FileManager.default.removeItem(at: dir) }
        let personality = dir.appendingPathComponent("db/x.asset/AssetData/Personalities/p.plist")
        try FileManager.default.createDirectory(at: personality.deletingLastPathComponent(), withIntermediateDirectories: true)
        let plist = ["Model": ["Policy": ["Allow": ["BundleIdentifiers": ["com.example.game"]]]]]
        try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0).write(to: personality)
        let db = dir.appendingPathComponent("db"), saved = dir.appendingPathComponent("rules.json")
        #expect(GameRules.load(from: db, remembered: saved).allowBundleIDs.contains("com.example.game"))
        try FileManager.default.removeItem(at: db)
        #expect(GameRules.load(from: db, remembered: saved).allowBundleIDs.contains("com.example.game"))
    }
}
