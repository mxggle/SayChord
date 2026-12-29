import AppKit
import XCTest
@testable import Lite

final class DictationToneTests: XCTestCase {
    func testNewAndUpgradedUsersDefaultToFelt() throws {
        let fresh = Config()
        XCTAssertEqual(fresh.dictationTone, .felt)
        XCTAssertTrue(fresh.playsSounds)
        let upgraded = try JSONDecoder().decode(Config.self, from: Data(#"{"playsSounds":true}"#.utf8))
        XCTAssertEqual(upgraded.dictationTone, .felt)
        XCTAssertTrue(upgraded.playsSounds)
        XCTAssertTrue(upgraded.damaged.isEmpty)
    }

    @MainActor
    func testSelectionSurvivesDisablingAndRelaunch() throws {
        let folder = try makeTemporaryDirectory()
        try Data(#"{"playsSounds":false}"#.utf8).write(to: folder.appendingPathComponent("config.json"))
        let store = Store(directory: folder)
        XCTAssertEqual(store.config.dictationTone, .felt)
        XCTAssertFalse(store.config.playsSounds)
        for tone in DictationTone.allCases {
            store.config.playsSounds = true
            store.config.dictationTone = tone
            store.config.playsSounds = false
            let loaded = Store(directory: folder)
            XCTAssertNil(loaded.loadProblem)
            XCTAssertFalse(loaded.config.playsSounds)
            XCTAssertEqual(loaded.config.dictationTone, tone)
        }
    }

    @MainActor
    func testShortDistinctSoundsDecodeAndFadeToSilence() throws {
        var waveforms = Set<Data>()
        for tone in DictationTone.allCases where tone != .classic {
            for cue in DictationTone.Cue.allCases {
                let samples = try XCTUnwrap(tone.samples(cue))
                XCTAssertEqual(samples.first, 0)
                XCTAssertLessThan(abs(try XCTUnwrap(samples.last)), 0.00001)
                XCTAssertLessThan(try XCTUnwrap(samples.map(abs).max()), 0.5)
                let power = samples.reduce(0) { $0 + $1 * $1 } / Float(samples.count)
                XCTAssertTrue((0.003...0.008).contains(power))
                let data = Recognizer.wav(samples)
                let sound = try XCTUnwrap(NSSound(data: data))
                XCTAssertEqual(sound.duration, Double(samples.count) / 16_000, accuracy: 0.001)
                XCTAssertLessThan(sound.duration, 0.35)
                XCTAssertTrue(waveforms.insert(data).inserted)
            }
        }
        XCTAssertEqual(waveforms.count, 6)
        XCTAssertNil(DictationTone.classic.samples(.start))
        XCTAssertNil(DictationTone.classic.samples(.stop))
    }
}
