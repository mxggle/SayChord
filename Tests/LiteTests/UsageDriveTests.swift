import XCTest
@testable import Lite

@MainActor
final class UsageDriveTests: XCTestCase {
    private func snapshot(_ history: History) throws -> UsageSnapshot {
        try History.exportUsage(from: history.databaseURL, source: XCTUnwrap(history.usageSource()))
    }

    private func file(_ root: URL, _ id: UUID) -> URL {
        root.appendingPathComponent("SayChord/RecordingStats/\(id.uuidString).json")
    }

    func testTwoDatabasesSyncTwiceWithoutExportingRemoteTotalsOrContent() async throws {
        let drive = UsageDrive(), root = try makeTemporaryDirectory()
        let a = History(directory: try makeTemporaryDirectory())
        let b = History(directory: try makeTemporaryDirectory())
        let date = Date()
        let entry = HistoryEntry(date: date, raw: "private-transcript", final: "private-final", app: "private-app",
                                 action: "private-action", engine: "private-model", seconds: 3.5,
                                 problem: "private-error", audioPath: "/private-audio.wav")
        a.save(entry)
        b.save(HistoryEntry(date: date, raw: "private-other", seconds: 5))
        let first = try snapshot(a), second = try snapshot(b)
        XCTAssertNotEqual(first.source, second.source)
        _ = try await drive.exchange(first, root: root)
        _ = try await drive.exchange(second, root: root)

        for _ in 0..<2 {
            for history in [a, b] {
                let local = try snapshot(history)
                let result = try await drive.exchange(local, root: root)
                XCTAssertFalse(result.pending)
                let combined = history.recordingDays(including: result.snapshots)
                XCTAssertEqual(combined.map(\.count), [2])
                XCTAssertEqual(combined.map(\.seconds), [8.5])
                XCTAssertEqual(history.recordingDays().map(\.count), [1])
            }
        }
        let directory = file(root, first.source).deletingLastPathComponent()
        let files = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(Set(files), Set([first, second].map { "\($0.source.uuidString).json" }))
        for local in [first, second] {
            let data = try Data(contentsOf: file(root, local.source))
            XCTAssertEqual(try UsageSnapshot.decode(data), local)
            let text = String(decoding: data, as: UTF8.self)
            XCTAssertFalse(text.contains("private-"))
            XCTAssertFalse(text.contains(entry.id.uuidString))
        }
    }

    func testSourceSurvivesReopenAndOlderLocalSnapshotCannotRollBackTheDrive() async throws {
        let drive = UsageDrive(), root = try makeTemporaryDirectory(), directory = try makeTemporaryDirectory()
        let date = Date()
        let old: UsageSnapshot
        do {
            let history = History(directory: directory)
            history.save(HistoryEntry(date: date, seconds: 1.5))
            old = try snapshot(history)
            _ = try await drive.exchange(old, root: root)
        }
        let reopened = History(directory: directory)
        XCTAssertEqual(reopened.recordingDays(including: [old]).map(\.count), [1])
        XCTAssertEqual(reopened.usageSource(), old.source)
        reopened.save(HistoryEntry(date: date, seconds: 4))
        reopened.deleteAll()
        let current = try snapshot(reopened)
        _ = try await drive.exchange(current, root: root)
        let replay = try await drive.exchange(old, root: root)
        XCTAssertEqual(replay.snapshots, [current])
        XCTAssertEqual(try UsageSnapshot.decode(Data(contentsOf: file(root, old.source))), current)
        XCTAssertEqual(reopened.recordingDays(including: replay.snapshots).map(\.seconds), [5.5])
    }

    func testCorruptOrWrongSourceFileIsNeverOverwritten() async throws {
        let drive = UsageDrive(), root = try makeTemporaryDirectory()
        let local = UsageSnapshot(source: UUID(), days: [.init(day: 20250506, count: 1, seconds: 1)])
        _ = try await drive.exchange(local, root: root)
        let own = file(root, local.source)
        let foreign = try JSONEncoder().encode(UsageSnapshot(source: UUID(), days: local.days))
        for bytes in [Data("{".utf8), foreign] {
            try bytes.write(to: own)
            do {
                _ = try await drive.exchange(local, root: root)
                XCTFail("A corrupt or misidentified file must stop the write")
            } catch is DecodingError {
            } catch UsageDrive.Issue.invalidData {}
            XCTAssertEqual(try Data(contentsOf: own), bytes)
        }
    }

    func testRejectsLinkedDirectoryAndLinkedSnapshot() async throws {
        let drive = UsageDrive(), fm = FileManager.default
        let root = try makeTemporaryDirectory(), outside = try makeTemporaryDirectory()
        let local = UsageSnapshot(source: UUID(), days: [.init(day: 20250506, count: 1, seconds: 1)])
        try fm.createSymbolicLink(at: root.appendingPathComponent("SayChord"), withDestinationURL: outside)
        do {
            _ = try await drive.exchange(local, root: root)
            XCTFail("The drive must not follow a linked directory")
        } catch UsageDrive.Issue.unsafeItem {}
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: outside.path).isEmpty)

        let fresh = try makeTemporaryDirectory(), own = file(fresh, local.source)
        let target = outside.appendingPathComponent("other.json")
        let bytes = try JSONEncoder().encode(UsageSnapshot(source: local.source, days: []))
        try bytes.write(to: target)
        try fm.createDirectory(at: own.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: own, withDestinationURL: target)
        do {
            _ = try await drive.exchange(local, root: fresh)
            XCTFail("The drive must not follow a linked snapshot")
        } catch UsageDrive.Issue.unsafeItem {}
        XCTAssertTrue(try own.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
        XCTAssertEqual(try Data(contentsOf: target), bytes)
    }

    func testEvictedSnapshotIsNotRecreatedBeforeDownload() async throws {
        let drive = UsageDrive(), root = try makeTemporaryDirectory()
        let local = UsageSnapshot(source: UUID(), days: [.init(day: 20250506, count: 1, seconds: 1)])
        let own = file(root, local.source), folder = own.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data().write(to: folder.appendingPathComponent(".\(own.lastPathComponent).icloud"))
        do {
            _ = try await drive.exchange(local, root: root)
            XCTFail("The placeholder already represents this source")
        } catch UsageDrive.Issue.notDownloaded {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: own.path))
    }
}
