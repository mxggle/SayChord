import AVFoundation
import Speech

/// Apple's on-device recognizer. It needs one language, it cannot detect it.
@available(macOS 26.0, *)
enum AppleSpeech {
    static func locale(for language: String?) -> Locale {
        switch language {
        case "zh": Locale(identifier: "zh-CN")
        case "ja": Locale(identifier: "ja-JP")
        case "en": Locale(identifier: "en-US")
        case let code?: Locale(identifier: code)
        case nil: Locale.current
        }
    }

    static func transcribe(_ samples: [Float], language: String?) async throws -> String {
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: locale(for: language)) else {
            throw AIError(message: "Apple 语音不支持这个语言")
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
        if let install = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            try await install.downloadAndInstall()
        }
        guard let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw AIError(message: "Apple 语音没有准备好")
        }
        let buffer = try convert(samples, to: format)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        async let text: String = {
            var parts = ""
            for try await result in transcriber.results { parts += String(result.text.characters) }
            return parts
        }()
        let (input, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        continuation.yield(AnalyzerInput(buffer: buffer))
        continuation.finish()
        if let last = try await analyzer.analyzeSequence(input) {
            try await analyzer.finalizeAndFinish(through: last)
        } else {
            await analyzer.cancelAndFinishNow()
        }
        return try await text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func convert(_ samples: [Float], to format: AVAudioFormat) throws -> AVAudioPCMBuffer {
        let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let input = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(samples.count)),
              let converter = AVAudioConverter(from: source, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(samples.count) * format.sampleRate / 16_000) + 1024)
        else { throw AIError(message: "音频格式无法转换") }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        nonisolated(unsafe) var fed = false
        nonisolated(unsafe) let once = input
        var failure: NSError?
        converter.convert(to: output, error: &failure) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return once
        }
        if let failure { throw failure }
        return output
    }
}
