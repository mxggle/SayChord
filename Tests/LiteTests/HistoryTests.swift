import SQLite3
import XCTest
@testable import Lite

@MainActor
final class HistoryTests: XCTestCase {
    private func makeHistory() throws -> History { History(directory: try makeTemporaryDirectory()) }

    func testSavedEntryIsReadBack() throws {
        let history = try makeHistory()
        let entry = HistoryEntry(date: Date(timeIntervalSince1970: 1_000), raw: "raw", final: "final", app: "a", action: "b",
                                 engine: "c", seconds: 1.5, speechMs: 2, aiMs: 3, problem: "p", audioPath: "/x")
        history.save(entry)
        XCTAssertEqual(history.entries(), [entry])
    }

    func testSearchTreatsPercentLiterally() throws {
        let history = try makeHistory()
        history.save(HistoryEntry(final: "100% done"))
        history.save(HistoryEntry(final: "100 done"))
        XCTAssertEqual(history.entries(matching: "0%").map(\.final), ["100% done"])
    }

    func testSearchTreatsUnderscoreLiterally() throws {
        let history = try makeHistory()
        history.save(HistoryEntry(raw: "a_b"))
        history.save(HistoryEntry(raw: "axb"))
        XCTAssertEqual(history.entries(matching: "a_b").map(\.raw), ["a_b"])
    }

    func testSavingTheSameIdUpdatesTheEntry() throws {
        let history = try makeHistory()
        var entry = HistoryEntry(final: "old")
        history.save(entry)
        entry.final = "new"
        history.save(entry)
        XCTAssertEqual(history.entries().map(\.final), ["new"])
    }

    func testPurgeRemovesOnlyOldEntries() throws {
        let history = try makeHistory()
        history.save(HistoryEntry(date: Date().addingTimeInterval(-10 * 86_400), final: "old"))
        history.save(HistoryEntry(final: "new"))
        history.purge(olderThanDays: 0)
        XCTAssertEqual(history.entries().count, 2)
        history.purge(olderThanDays: 7)
        XCTAssertEqual(history.entries().map(\.final), ["new"])
    }

    func testDeleteAllEmptiesTheHistory() throws {
        let history = try makeHistory()
        history.save(HistoryEntry(final: "a"))
        history.save(HistoryEntry(final: "b"))
        history.deleteAll()
        XCTAssertTrue(history.entries().isEmpty)
    }

    func testRecordingDaysMigrateAllLegacyRowsOnceAcrossLocalMidnight() throws {
        let directory = try makeTemporaryDirectory()
        let calendar = Calendar.current
        let midnight = calendar.startOfDay(for: Date())
        let previous = midnight.addingTimeInterval(-1)
        do {
            var db: OpaquePointer?
            let status = sqlite3_open(directory.appendingPathComponent("history.sqlite").path, &db)
            defer { sqlite3_close(db) }
            XCTAssertEqual(status, SQLITE_OK)
            let sql = """
            CREATE TABLE entry(id TEXT PRIMARY KEY, date REAL, raw TEXT, final TEXT, app TEXT, action TEXT, engine TEXT,
                seconds REAL, speech_ms INTEGER, ai_ms INTEGER, problem TEXT, audio TEXT);
            WITH RECURSIVE rows(n) AS (VALUES(1) UNION ALL SELECT n+1 FROM rows WHERE n<204)
            INSERT INTO entry(id, date, seconds)
            SELECT printf('00000000-0000-4000-8000-%012d', n),
                   CASE WHEN n<=201 THEN \(previous.timeIntervalSince1970) ELSE \(midnight.timeIntervalSince1970) END,
                   CASE WHEN n<=201 THEN 1.25 WHEN n=202 THEN 2.5 WHEN n=203 THEN 0 ELSE -1 END
            FROM rows;
            """
            XCTAssertEqual(sqlite3_exec(db, sql, nil, nil, nil), SQLITE_OK)
        }
        for _ in 0..<2 {
            let history = History(directory: directory)
            let days = history.recordingDays()
            XCTAssertEqual(days.map(\.date), [calendar.startOfDay(for: previous), midnight])
            XCTAssertEqual(days.map(\.count), [201, 1])
            XCTAssertEqual(days.map(\.seconds), [251.25, 2.5])
        }
    }

    func testRecordingDaysCountFailedRecordingAndSuccessfulRetryOnlyOnce() throws {
        let history = try makeHistory()
        history.save(HistoryEntry(raw: "selected text", action: "Translate"))
        history.save(HistoryEntry(seconds: -1))
        XCTAssertTrue(history.recordingDays().isEmpty)
        var entry = HistoryEntry(seconds: 4.25, problem: "failed", audioPath: "/recording.wav")
        history.save(entry)
        XCTAssertEqual(history.recordingDays().map(\.count), [1])
        entry.raw = "transcript"
        entry.final = entry.raw
        entry.problem = ""
        entry.audioPath = ""
        history.save(entry)
        entry.final = "cleaned transcript"
        history.save(entry)
        history.delete(entry.id)
        entry.seconds = 7.5
        history.save(entry)
        let days = history.recordingDays()
        XCTAssertEqual(days.map(\.count), [1])
        XCTAssertEqual(days.map(\.seconds), [4.25])
    }

    func testRecordingDaysSurviveDeletingPurgingAndClearingHistory() throws {
        let directory = try makeTemporaryDirectory()
        let now = Date()
        let old = now.addingTimeInterval(-10 * 86_400)
        do {
            let history = History(directory: directory)
            let entry = HistoryEntry(date: now, seconds: 3.5)
            history.save(entry)
            history.save(HistoryEntry(date: old, seconds: 40, problem: "cancelled", audioPath: "/kept.wav"))
            history.save(HistoryEntry(date: now, seconds: 2))
            history.delete(entry.id)
            XCTAssertEqual(history.entries().count, 2)
            history.purge(olderThanDays: 7)
            XCTAssertEqual(history.entries().count, 1)
            history.deleteAll()
            XCTAssertTrue(history.entries().isEmpty)
            XCTAssertEqual(history.recordingDays().map(\.count), [1, 2])
        }
        let reopened = History(directory: directory)
        XCTAssertTrue(reopened.entries().isEmpty)
        let days = reopened.recordingDays()
        XCTAssertEqual(days.map(\.date), [old, now].map { Calendar.current.startOfDay(for: $0) })
        XCTAssertEqual(days.map(\.count), [1, 2])
        XCTAssertEqual(days.map(\.seconds), [40, 5.5])
    }

    func testOverviewUsesLocalCalendarDaysAndSumsBeforeRounding() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let today = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 3, day: 10)))
        let days = try [0, 1, 6, 7, 29, 30].map { offset in
            RecordingDay(date: try XCTUnwrap(calendar.date(byAdding: .day, value: -offset, to: today)), count: 1, seconds: 10.4)
        }
        let summary = RecordingSummary(days: days, now: today, calendar: calendar)
        XCTAssertEqual(summary.total.count, 6)
        XCTAssertEqual(summary.periods.map(\.count), [1, 1, 3, 5])
        XCTAssertEqual(summary.week.map(\.count), [1, 1, 0, 0, 0, 0, 1])
        XCTAssertEqual(RecordingSummary.duration(summary.total.seconds), "1 分 2 秒")
        XCTAssertEqual(RecordingSummary.duration(59.9), "1 分钟")
        XCTAssertEqual(RecordingSummary.duration(0.4), "不足 1 秒")
        XCTAssertEqual(RecordingSummary.duration(0), "0 秒")
        XCTAssertEqual(RecordingSummary(days: []).total.count, 0)
    }
}
