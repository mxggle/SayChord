import AVFoundation
import XCTest
@testable import Lite

final class RecoveryAudioTests: XCTestCase {
    /// What is left after a crash: a header that says "no samples", followed by 16 kHz PCM16 samples.
    private func writeInterruptedRecording(samples: Int, in directory: URL) throws -> URL {
        var data = Data()
        func text(_ s: String) { data.append(contentsOf: s.utf8) }
        func number<T: FixedWidthInteger>(_ v: T) { withUnsafeBytes(of: v.littleEndian) { data.append(contentsOf: $0) } }
        text("RIFF"); number(UInt32(36)); text("WAVE"); text("fmt "); number(UInt32(16))
        number(UInt16(1)); number(UInt16(1)); number(UInt32(16_000)); number(UInt32(32_000)); number(UInt16(2)); number(UInt16(16))
        text("data"); number(UInt32(0))
        data.append(Data(count: samples * 2))
        let url = directory.appendingPathComponent("active-dictation-recovery.wav")
        try data.write(to: url)
        return url
    }

    func testInterruptedRecordingBecomesAReadableRecovery() throws {
        let directory = try makeTemporaryDirectory()
        let active = try writeInterruptedRecording(samples: 32_000, in: directory)
        let store = DictationRecoveryAudioStore(directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: active.path))
        XCTAssertEqual(store.recoveryURLs.count, 1)
        let url = try XCTUnwrap(store.latestRecoveryURL)
        XCTAssertEqual(try AVAudioFile(forReading: url).length, 32_000)
    }

    func testTinyInterruptedRecordingIsRemoved() throws {
        let directory = try makeTemporaryDirectory()
        let active = try writeInterruptedRecording(samples: 4_000, in: directory)
        let store = DictationRecoveryAudioStore(directory: directory)
        XCTAssertFalse(FileManager.default.fileExists(atPath: active.path))
        XCTAssertTrue(store.recoveryURLs.isEmpty)
    }
}
