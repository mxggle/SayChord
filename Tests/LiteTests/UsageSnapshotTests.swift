import XCTest
@testable import Lite

final class UsageSnapshotTests: XCTestCase {
    private typealias Day = UsageSnapshot.Day

    func testTwoOfflineSourcesMergeWithoutCountingStaleOrRepeatedSnapshots() throws {
        let a = UUID(), b = UUID()
        let first = UsageSnapshot(source: a, days: [Day(day: 20240228, count: 1, seconds: 4.5)])
        let updated = UsageSnapshot(source: a, days: [
            Day(day: 20240229, count: 2, seconds: 10),
            Day(day: 20240228, count: 3, seconds: 9.75)
        ])
        let other = UsageSnapshot(source: b, days: [
            Day(day: 20240301, count: 1, seconds: 0.5),
            Day(day: 20240229, count: 1, seconds: 7.25)
        ])
        XCTAssertEqual(updated.combining(other), updated)
        let synced = try UsageSnapshot.decode(JSONEncoder().encode(updated))
        XCTAssertEqual(synced, updated)

        let calendar = Calendar(identifier: .gregorian)
        let feb28 = try XCTUnwrap(calendar.date(from: DateComponents(year: 2024, month: 2, day: 28)))
        let dates = try (0...2).map { try XCTUnwrap(calendar.date(byAdding: .day, value: $0, to: feb28)) }
        for snapshots in [[first, synced, other, updated, other], [other, synced, first]] {
            let rows = UsageSnapshot.totals(snapshots)
            XCTAssertEqual(rows.map(\.date), dates)
            XCTAssertEqual(rows.map(\.count), [3, 3, 1])
            XCTAssertEqual(rows.map(\.seconds), [9.75, 17.25, 0.5])
        }
    }

    func testSameSourceConflictsPreserveBothDaysAndEachCountersMaximum() {
        let source = UUID()
        let older = UsageSnapshot(source: source, days: [
            Day(day: 20241231, count: 1, seconds: 2),
            Day(day: 20250101, count: 4, seconds: 20)
        ])
        let conflict = UsageSnapshot(source: source, days: [
            Day(day: 20250101, count: 3, seconds: 21),
            Day(day: 20250102, count: 1, seconds: 6)
        ])
        let merged = older.combining(conflict)
        XCTAssertEqual(merged.days, [
            Day(day: 20241231, count: 1, seconds: 2),
            Day(day: 20250101, count: 4, seconds: 21),
            Day(day: 20250102, count: 1, seconds: 6)
        ])
        XCTAssertEqual(conflict.combining(older), merged)
        XCTAssertEqual(merged.combining(older).combining(merged), merged)
    }

    func testEmptySnapshotAndExportedFields() throws {
        let empty = UsageSnapshot(source: UUID(), days: [])
        XCTAssertEqual(try UsageSnapshot.decode(JSONEncoder().encode(empty)), empty)
        XCTAssertTrue(UsageSnapshot.totals([empty]).isEmpty)
        let snapshot = UsageSnapshot(source: UUID(), days: [Day(day: 20251231, count: 1, seconds: 1.25)])
        let data = try JSONEncoder().encode(snapshot)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(Set(json.keys), ["version", "source", "days"])
        let day = try XCTUnwrap((json["days"] as? [[String: Any]])?.first)
        XCTAssertEqual(Set(day.keys), ["day", "count", "seconds"])
    }

    func testInvalidSnapshotIsRejectedAsAWhole() {
        let source = UUID().uuidString
        let valid = #"{"day":20240229,"count":1,"seconds":0.5}"#
        func file(_ rows: String, version: Int = 1, id: String = source) -> Data {
            Data(#"{"version":\#(version),"source":"\#(id)","days":[\#(rows)]}"#.utf8)
        }
        XCTAssertNoThrow(try UsageSnapshot.decode(file(valid)))
        XCTAssertThrowsError(try UsageSnapshot.decode(file(valid, version: 2)))
        XCTAssertThrowsError(try UsageSnapshot.decode(file(valid, id: "not-a-uuid")))
        XCTAssertThrowsError(try UsageSnapshot.decode(file("\(valid),\(valid)")))
        XCTAssertThrowsError(try UsageSnapshot.decode(Data("{}".utf8)))
        XCTAssertThrowsError(try UsageSnapshot.decode(file(valid) + Data(repeating: 32, count: 2 * 1024 * 1024)))
        for day in [0, -1, 20230229, 20240230, 20240003, 20241301, 20240100, Int.max] {
            XCTAssertThrowsError(try UsageSnapshot.decode(file(#"\#(valid),{"day":\#(day),"count":1,"seconds":1}"#)))
        }
        for count in ["0", "-1", "1.5", "\(Int.max)"] {
            XCTAssertThrowsError(try UsageSnapshot.decode(file(#"{"day":20240229,"count":\#(count),"seconds":1}"#)))
        }
        for seconds in ["0", "-1", "1e309", "1e308", "null", #""NaN""#] {
            XCTAssertThrowsError(try UsageSnapshot.decode(file(#"{"day":20240229,"count":1,"seconds":\#(seconds)}"#)))
        }
    }
}
