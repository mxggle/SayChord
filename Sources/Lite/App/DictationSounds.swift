import AppKit

/// One pair at a time. Rendering happens when the preference changes, never on a hotkey.
@MainActor
final class DictationSounds {
    private var sounds: [DictationTone.Cue: NSSound] = [:]
    private var previewTask: Task<Void, Never>?

    func prepare(_ tone: DictationTone?) {
        cancelPreview()
        for sound in sounds.values where sound.isPlaying { sound.stop() }
        sounds.removeAll()
        guard let tone else { return }
        for cue in DictationTone.Cue.allCases {
            if let samples = tone.samples(cue) {
                sounds[cue] = NSSound(data: Recognizer.wav(samples))
            } else {
                sounds[cue] = NSSound(named: cue == .start ? "Tink" : "Pop")
            }
        }
    }

    func play(_ cue: DictationTone.Cue) {
        guard let sound = sounds[cue] else { return }
        if sound.isPlaying { sound.stop() }
        sound.play()
    }

    func preview() {
        cancelPreview()
        guard let stop = sounds[.stop] else { return }
        play(.start)
        previewTask = Task { [weak self] in
            do {
                try await Task.sleep(for: .milliseconds(800))
                self?.play(.stop)
                try await Task.sleep(for: .seconds(stop.duration + 0.1))
                self?.previewTask = nil
            } catch { return }
        }
    }

    func cancelPreview() {
        guard let previewTask else { return }
        previewTask.cancel()
        self.previewTask = nil
        for sound in sounds.values where sound.isPlaying { sound.stop() }
    }
}
