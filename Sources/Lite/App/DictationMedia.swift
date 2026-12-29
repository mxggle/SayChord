import AppKit
import CShim
import Synchronization

struct PlaybackSnapshot: Equatable {
    let track: String
    let playing: Bool
    var position: Double? = nil

    func stillPaused(at previous: Self) -> Bool {
        guard !playing, !previous.playing, !track.isEmpty, track == previous.track else { return false }
        switch (position, previous.position) {
        case let (.some(a), .some(b)): return abs(a - b) < 0.5
        case (nil, nil): return true
        default: return false
        }
    }
}

protocol DictationPlayer: AnyObject {
    var current: Bool { get }
    func snapshot() -> PlaybackSnapshot?
    func pause() -> Bool
    func resume()
}

/// A confirmed pause belongs to one recording. Never send Play based only on a successful Pause command.
struct MediaInterruption {
    private let player: any DictationPlayer
    private let paused: PlaybackSnapshot

    static func begin(on player: any DictationPlayer, wanted: () -> Bool) -> Self? {
        guard wanted(), player.current else { return nil }
        let before = player.snapshot()
        // When the player has no readable track, a dedicated Pause is safe, but Play is not.
        guard before?.playing != false, wanted(), player.current, player.pause(),
              let before, !before.track.isEmpty else { return nil }
        for delay in [0.0, 0.04, 0.10, 0.16] {
            if delay > 0 { Thread.sleep(forTimeInterval: delay) }
            guard player.current, let after = player.snapshot(), after.track == before.track else { return nil }
            if !after.playing { return Self(player: player, paused: after) }
        }
        return nil
    }

    /// Return false if another recording needs to keep this pause.
    @discardableResult
    func finish(ifIdle: () -> Bool) -> Bool {
        guard ifIdle() else { return false }
        guard player.current, let now = player.snapshot(),
              now.stillPaused(at: paused), player.current else { return true }
        guard ifIdle() else { return false }
        player.resume()
        return true
    }
}

/// Only the background queue touches player APIs. The microphone never waits on another process.
final class DictationMedia: Sendable {
    private let queue = DispatchQueue(label: "SayChord.recording.media", qos: .userInitiated)
    private let active = Mutex(false)
    private let session = Mutex<MediaInterruption?>(nil)
    private let resolve: @Sendable () -> (any DictationPlayer)?

    init(resolve: @escaping @Sendable () -> (any DictationPlayer)? = { SystemPlayer() }) {
        self.resolve = resolve
    }

    func begin() { setRecording(true) }
    func end() { setRecording(false) }

    /// Only termination waits, and never indefinitely for a blocked player.
    func finishBeforeQuit() {
        end()
        let done = DispatchSemaphore(value: 0)
        queue.async { done.signal() }
        _ = done.wait(timeout: .now() + .milliseconds(600))
    }

    private func setRecording(_ recording: Bool) {
        let changed = active.withLock { old in
            defer { old = recording }
            return old != recording
        }
        guard changed else { return }
        queue.async { [self] in
            session.withLock { interruption in
                if active.withLock({ $0 }) {
                    guard interruption == nil, let player = resolve() else { return }
                    interruption = MediaInterruption.begin(on: player) { self.active.withLock { $0 } }
                } else if let pending = interruption {
                    if pending.finish(ifIdle: { !self.active.withLock { $0 } }) { interruption = nil }
                }
            }
        }
    }
}

private final class SystemPlayer: DictationPlayer {
    private let target: SCMediaTarget
    private let app: NSRunningApplication
    private let probe: PlayerProbe

    init?() {
        guard let target = SCMediaTarget.current(), let app = NSRunningApplication(processIdentifier: target.pid),
              let bundle = app.bundleIdentifier, !app.isTerminated else { return nil }
        self.target = target
        self.app = app
        probe = PlayerProbe(pid: target.pid, bundle: bundle)
    }

    var current: Bool { !app.isTerminated && target.stillCurrent }
    func snapshot() -> PlaybackSnapshot? { probe.read() }
    func pause() -> Bool { target.pause() }
    func resume() { _ = target.resume() }
}
