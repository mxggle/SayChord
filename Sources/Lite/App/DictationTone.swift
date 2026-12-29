import Foundation

enum DictationTone: String, CaseIterable, Codable {
    case felt, wood, drop, classic

    var title: String {
        switch self {
        case .felt: "暖琴"
        case .wood: "木音"
        case .drop: "水滴"
        case .classic: "经典"
        }
    }

    enum Cue: CaseIterable { case start, stop }

    // Render once at the same 16 kHz mono rate as our PCM encoder. Classic uses macOS sounds.
    func samples(_ cue: Cue) -> [Float]? {
        let up = cue == .start
        let duration: Double
        switch self {
        case .felt: duration = 0.32
        case .wood: duration = 0.17
        case .drop: duration = 0.21
        case .classic: return nil
        }
        let tau = 2 * Double.pi
        func note(_ time: Double, _ frequency: Double) -> Double {
            guard time > 0 else { return 0 }
            let phase = tau * frequency * time
            let body = sin(phase) + 0.17 * sin(2.003 * phase) * exp(-24 * time)
            return (1 - exp(-230 * time)) * exp(-14 * time) * body
        }
        return (0..<Int(duration * 16_000)).map { i in
            let t = Double(i) / 16_000
            let value: Double
            switch self {
            case .felt:
                // A broken fifth with a quiet octave underneath.
                let first = up ? 392.0 : 587.33
                let second = up ? 587.33 : 392.0
                value = 0.26 * (note(t, first) + 0.86 * note(t - 0.075, second) + 0.23 * note(t, 196))
            case .wood:
                // A short, rounded mallet attack with a fast-decaying inharmonic overtone.
                let phase = tau * (up ? 659.26 : 440) * t
                let strike = sin(phase) + 0.33 * sin(2.74 * phase) * exp(-85 * t)
                let body = strike + 0.36 * sin(phase * 0.5) * exp(-7 * t)
                value = 0.35 * (1 - exp(-710 * t)) * exp(-32 * t) * body
            case .drop:
                // Integrate an exponential pitch slide so the wave stays phase-continuous.
                let end = up ? 880.0 : 440.0
                let slide = (up ? -405.0 : 335.0) * 0.034 * (1 - exp(-t / 0.034))
                let phase = tau * (end * t + slide)
                let body = sin(phase) + 0.14 * sin(phase * 2) * exp(-21 * t)
                value = 0.30 * (1 - exp(-320 * t)) * exp(-21 * t) * body
            case .classic: return 0
            }
            let fade = 0.5 - 0.5 * cos(Double.pi * min(1, (duration - t) / 0.035))
            return Float(value * fade)
        }
    }
}
