import XCTest
@testable import Lite

final class DictationMediaTests: XCTestCase {
    private final class Player: DictationPlayer {
        var current = true
        var state: PlaybackSnapshot? = .init(track: "first", playing: true, position: 4)
        var commands = [String]()
        var handlesPause = true
        var pauseSucceeded = true
        var trackAfterPause = "first"

        func snapshot() -> PlaybackSnapshot? { state }
        func pause() -> Bool {
            commands.append("pause")
            if handlesPause { state = .init(track: trackAfterPause, playing: false, position: 4.1) }
            return pauseSucceeded
        }
        func resume() { commands.append("play") }
    }

    func testWebPlayerLabelsAndPageIdentity() throws {
        XCTAssertEqual(BrowserPlayback.playing(label: "Pause (k)"), true)
        XCTAssertEqual(BrowserPlayback.playing(label: "播放（k）"), false)
        XCTAssertEqual(BrowserPlayback.playing(label: "一時停止"), true)
        XCTAssertNil(BrowserPlayback.playing(label: "Play playlist"))
        let a = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=one&t=12"))
        let b = try XCTUnwrap(URL(string: "https://www.youtube.com/watch?v=two"))
        XCTAssertNil(BrowserPlayback.mediaKey(url: a, title: ""))
        let key = try XCTUnwrap(BrowserPlayback.mediaKey(url: a, title: "video"))
        XCTAssertNotEqual(key, BrowserPlayback.mediaKey(url: b, title: "video"))
        XCTAssertNotEqual(key, BrowserPlayback.mediaKey(url: a, title: "other"))
        let site = try XCTUnwrap(URL(string: "https://notyoutube.com/watch?v=one"))
        XCTAssertNil(BrowserPlayback.mediaKey(url: site, title: "video"))
    }

    func testCancelDuringLookupDoesNotPauseLater() {
        final class Lookup: @unchecked Sendable {
            let entered = DispatchSemaphore(value: 0)
            let release = DispatchSemaphore(value: 0)
            let player = Player()
        }
        let lookup = Lookup()
        let media = DictationMedia {
            lookup.entered.signal()
            _ = lookup.release.wait(timeout: .now() + 2)
            return lookup.player
        }
        media.begin()
        XCTAssertEqual(lookup.entered.wait(timeout: .now() + 1), .success)
        media.end()
        lookup.release.signal()
        media.finishBeforeQuit()
        XCTAssertTrue(lookup.player.commands.isEmpty)
    }

    func testRestartKeepsPauseUntilTheNextStop() throws {
        let player = Player()
        let paused = try XCTUnwrap(MediaInterruption.begin(on: player) { true })
        XCTAssertFalse(paused.finish { false })
        XCTAssertEqual(player.commands, ["pause"])
        XCTAssertTrue(paused.finish { true })
        XCTAssertEqual(player.commands, ["pause", "play"])
    }

    func testResumesOnlyAfterConfirmedPause() {
        let player = Player()
        let paused = MediaInterruption.begin(on: player) { true }
        XCTAssertEqual(player.commands, ["pause"])
        paused?.finish { true }
        XCTAssertEqual(player.commands, ["pause", "play"])
    }

    func testAlreadyPausedOrStaleRequestHasNoEffect() {
        let player = Player()
        XCTAssertNil(MediaInterruption.begin(on: player) { false })
        player.state = .init(track: "first", playing: false)
        XCTAssertNil(MediaInterruption.begin(on: player) { true })
        XCTAssertTrue(player.commands.isEmpty)
    }

    func testNeverStartsAnotherTrackOrOverridesUserPlayback() {
        for change in 0...5 {
            let player = Player()
            let paused = MediaInterruption.begin(on: player) { true }
            XCTAssertNotNil(paused)
            switch change {
            case 0: player.current = false
            case 1: player.state = .init(track: "other", playing: false, position: 4.1)
            case 2: player.state = .init(track: "first", playing: true, position: 4.1)
            case 3: player.state = .init(track: "first", playing: false, position: 18)
            case 4: player.state = nil
            default: break
            }
            paused?.finish { change != 5 }
            XCTAssertEqual(player.commands, ["pause"])
        }
    }

    func testUnconfirmedOrUnidentifiedPauseCannotResume() {
        for change in 0...3 {
            let player = Player()
            switch change {
            case 0: player.handlesPause = false
            case 1: player.pauseSucceeded = false
            case 2: player.trackAfterPause = "another"
            default: player.state = nil
            }
            XCTAssertNil(MediaInterruption.begin(on: player) { true })
            XCTAssertEqual(player.commands, ["pause"])
        }
    }
}
