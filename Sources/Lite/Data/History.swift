import Foundation
import SQLite3

struct HistoryEntry: Identifiable, Hashable {
    var id = UUID()
    var date = Date()
    var raw = ""
    var final = ""
    var app = ""
    var action = ""
    var engine = ""
    var seconds = 0.0
    var speechMs = 0
    var aiMs = 0
    /// What went wrong, empty when everything worked.
    var problem = ""
    /// Kept recording that can be transcribed again.
    var audioPath = ""
}

struct RecordingDay: Identifiable {
    let date: Date
    let count: Int
    let seconds: Double
    var id: Date { date }
}

/// History in one SQLite file. Rows are read on demand, nothing is kept in memory.
@MainActor
final class History: ObservableObject {
    /// Changes on every write so open lists reload.
    @Published private(set) var revision = 0
    private var db: OpaquePointer?
    let databaseURL: URL
    private var source: UUID?
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(directory: URL = AppConstants.appSupportDirectory) {
        databaseURL = directory.appendingPathComponent("history.sqlite")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard sqlite3_open(databaseURL.path, &db) == SQLITE_OK else { db = nil; return }
        run("PRAGMA journal_mode=WAL")
        run("""
        CREATE TABLE IF NOT EXISTS entry(id TEXT PRIMARY KEY, date REAL, raw TEXT, final TEXT, app TEXT, action TEXT, engine TEXT,
        seconds REAL, speech_ms INTEGER, ai_ms INTEGER, problem TEXT, audio TEXT)
        """)
        run("CREATE INDEX IF NOT EXISTS entry_date ON entry(date DESC)")
        installRecordingStats()
    }

    isolated deinit { sqlite3_close(db) }

    // Keep only the opaque recording ID, local calendar day and duration. The insert
    // trigger runs in the existing history transaction, including writes from older
    // builds. Re-saving a transcript, retrying or deleting it cannot change the totals.
    private(set) var hasRecordingStats = false

    private func installRecordingStats() {
        guard let db, let check = prepare("SELECT 1 FROM sqlite_master WHERE type='trigger' AND name='recording_usage_insert'", []) else { return }
        hasRecordingStats = sqlite3_step(check) == SQLITE_ROW
        sqlite3_finalize(check)
        guard !hasRecordingStats else { return }
        let migration = """
        BEGIN IMMEDIATE;
        CREATE TABLE IF NOT EXISTS recording_usage(
            id TEXT PRIMARY KEY, day INTEGER NOT NULL, seconds REAL NOT NULL
        ) WITHOUT ROWID;
        INSERT OR IGNORE INTO recording_usage(id, day, seconds)
            SELECT id, strftime('%Y%m%d', CAST(date AS INTEGER), 'unixepoch', 'localtime'), seconds
            FROM entry WHERE seconds > 0;
        CREATE TRIGGER IF NOT EXISTS recording_usage_insert AFTER INSERT ON entry
        WHEN NEW.seconds > 0
        BEGIN
            INSERT INTO recording_usage(id, day, seconds)
            VALUES (NEW.id, strftime('%Y%m%d', CAST(NEW.date AS INTEGER), 'unixepoch', 'localtime'), NEW.seconds)
            ON CONFLICT(id) DO NOTHING;
        END;
        COMMIT;
        """
        hasRecordingStats = sqlite3_exec(db, migration, nil, nil, nil) == SQLITE_OK
        if !hasRecordingStats { run("ROLLBACK") }
    }

    /// Pin an anonymous identity to this ledger, independent of the computer name and Apple Account.
    func usageSource() -> UUID? {
        if let source { return source }
        guard hasRecordingStats else { return nil }
        run("CREATE TABLE IF NOT EXISTS usage_source (singleton INTEGER PRIMARY KEY CHECK(singleton = 1), id TEXT NOT NULL)")
        run("INSERT OR IGNORE INTO usage_source VALUES(1, ?)", [UUID().uuidString])
        guard let s = prepare("SELECT id FROM usage_source WHERE singleton=1", []) else { return nil }
        defer { sqlite3_finalize(s) }
        guard sqlite3_step(s) == SQLITE_ROW, let raw = sqlite3_column_text(s, 0) else { return nil }
        source = UUID(uuidString: String(cString: raw))
        return source
    }

    /// Remote days are display-only. They never enter the recording ledger or its exports.
    func recordingDays(including cloud: [UsageSnapshot] = []) -> [RecordingDay] {
        guard let db, let days = try? Self.dailyUsage(db) else { return [] }
        guard !cloud.isEmpty, let id = usageSource() else {
            return UsageSnapshot.totals([UsageSnapshot(source: source ?? UUID(), days: days)])
        }
        return UsageSnapshot.totals([UsageSnapshot(source: id, days: days)] + cloud)
    }

    /// The worker gets a separate, read-only SQLite connection. It never fetches the text or audio columns.
    nonisolated static func exportUsage(from url: URL, source: UUID) throws -> UsageSnapshot {
        var connection: OpaquePointer?
        defer { sqlite3_close(connection) }
        guard sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let connection
        else { throw CocoaError(.fileReadUnknown) }
        return try UsageSnapshot(source: source, days: dailyUsage(connection))
    }

    private nonisolated static func dailyUsage(_ connection: OpaquePointer) throws -> [UsageSnapshot.Day] {
        var statement: OpaquePointer?
        defer { sqlite3_finalize(statement) }
        let sql = "SELECT day, count(*), sum(seconds) FROM recording_usage GROUP BY day ORDER BY day"
        guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else { throw CocoaError(.fileReadUnknown) }
        var rows: [UsageSnapshot.Day] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                rows.append(.init(day: Int(sqlite3_column_int64(statement, 0)), count: Int(sqlite3_column_int64(statement, 1)),
                                  seconds: sqlite3_column_double(statement, 2)))
            case SQLITE_DONE: return rows
            default: throw CocoaError(.fileReadUnknown)
            }
        }
    }

    func save(_ e: HistoryEntry) {
        run("INSERT OR REPLACE INTO entry VALUES(?,?,?,?,?,?,?,?,?,?,?,?)",
            [e.id.uuidString, e.date.timeIntervalSince1970, e.raw, e.final, e.app, e.action, e.engine, e.seconds, e.speechMs, e.aiMs, e.problem, e.audioPath])
        revision += 1
    }

    func entries(matching search: String = "", limit: Int = 200) -> [HistoryEntry] {
        let filter = search.isEmpty ? "" : "WHERE final LIKE ?1 ESCAPE '\\' OR raw LIKE ?1 ESCAPE '\\'"
        let escaped = search.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        return query("SELECT * FROM entry \(filter) ORDER BY date DESC LIMIT \(limit)", search.isEmpty ? [] : ["%\(escaped)%"])
    }

    var latest: HistoryEntry? { query("SELECT * FROM entry WHERE final <> '' ORDER BY date DESC LIMIT 1").first }

    func delete(_ id: UUID) { run("DELETE FROM entry WHERE id=?", [id.uuidString]); revision += 1 }
    func deleteAll() { run("DELETE FROM entry"); run("VACUUM"); revision += 1 }

    /// 0 days keeps everything. Returns the kept recordings of the deleted entries.
    @discardableResult
    func purge(olderThanDays days: Int) -> [String] {
        guard days > 0 else { return [] }
        let limit = Date().timeIntervalSince1970 - Double(days) * 86_400
        let recordings = query("SELECT * FROM entry WHERE audio <> '' AND date < ?", [limit]).map(\.audioPath)
        run("DELETE FROM entry WHERE date < ?", [limit])
        revision += 1
        return recordings
    }

    var audioPaths: Set<String> { Set(query("SELECT * FROM entry WHERE audio <> ''").map(\.audioPath)) }

    private func prepare(_ sql: String, _ values: [Any]) -> OpaquePointer? {
        var statement: OpaquePointer?
        guard let db, sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return nil }
        for (i, value) in values.enumerated() {
            let n = Int32(i + 1)
            switch value {
            case let v as String: sqlite3_bind_text(statement, n, v, -1, Self.transient)
            case let v as Int: sqlite3_bind_int64(statement, n, Int64(v))
            case let v as Double: sqlite3_bind_double(statement, n, v)
            default: sqlite3_bind_null(statement, n)
            }
        }
        return statement
    }

    private func run(_ sql: String, _ values: [Any] = []) {
        guard let statement = prepare(sql, values) else { return }
        while sqlite3_step(statement) == SQLITE_ROW {}
        sqlite3_finalize(statement)
    }

    private func query(_ sql: String, _ values: [Any] = []) -> [HistoryEntry] {
        guard let s = prepare(sql, values) else { return [] }
        defer { sqlite3_finalize(s) }
        func text(_ i: Int32) -> String { sqlite3_column_text(s, i).map { String(cString: $0) } ?? "" }
        var rows: [HistoryEntry] = []
        while sqlite3_step(s) == SQLITE_ROW {
            rows.append(HistoryEntry(
                id: UUID(uuidString: text(0)) ?? UUID(), date: Date(timeIntervalSince1970: sqlite3_column_double(s, 1)),
                raw: text(2), final: text(3), app: text(4), action: text(5), engine: text(6), seconds: sqlite3_column_double(s, 7),
                speechMs: Int(sqlite3_column_int64(s, 8)), aiMs: Int(sqlite3_column_int64(s, 9)), problem: text(10), audioPath: text(11)
            ))
        }
        return rows
    }
}
