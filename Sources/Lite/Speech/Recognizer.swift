import AVFoundation
import Foundation
import QwenASR

struct Recognized {
    var text: String
    var engine: String
    var milliseconds: Int
}

/// Runs the chosen speech engine. It never switches to another one by itself: a local choice
/// that fails is an error, not a reason to send the audio to a cloud service.
@MainActor
final class Recognizer: ObservableObject {
    enum LocalState: Equatable { case unloaded, loading, ready }

    @Published private(set) var localState: LocalState = .unloaded
    private let store: Store
    private let library: ModelLibrary
    private let qwen = QwenEngine()
    private var unloadTask: Task<Void, Never>?
    private var uses = 0

    init(store: Store, library: ModelLibrary) {
        self.store = store
        self.library = library
    }

    /// Why dictation cannot work right now, nil when it can.
    var missing: String? {
        switch store.config.speech {
        case nil: "还没有选择识别模型"
        case .qwen(let folder): library.installed.contains(folder) ? nil : "本地模型 \(folder) 不在这台 Mac 上"
        case .apple: if #available(macOS 26.0, *) { nil } else { "Apple 语音需要 macOS 26" }
        case .cloud(let choice): choice.model.isEmpty ? "还没有填写云端识别模型的名称" : store.config.service(choice.serviceID) == nil ? "语音服务已停用或删除" : nil
        }
    }

    /// Host that receives the audio, nil when it stays on this Mac.
    var cloudHost: String? {
        guard case .cloud(let choice) = store.config.speech, let service = store.config.service(choice.serviceID), !service.isLocal else { return nil }
        return service.name
    }

    var title: String {
        switch store.config.speech {
        case nil: "未选择"
        case .qwen(let folder): ModelLibrary.known.first { $0.folder == folder }?.title ?? folder
        case .apple: "Apple 语音"
        case .cloud(let choice): "\(store.config.service(choice.serviceID)?.name ?? "?") · \(choice.model)"
        }
    }

    /// Called when recording starts, so the model is usually ready when the user stops talking.
    func prepare() {
        guard case .qwen(let folder) = store.config.speech, missing == nil else { return }
        Task { try? await loadQwen(folder) }
    }

    private func loadQwen(_ folder: String) async throws {
        unloadTask?.cancel()
        uses += 1
        defer { uses -= 1; scheduleUnload() }
        if localState != .ready { localState = .loading }
        do {
            try await qwen.load(library.url(folder))
            localState = .ready
        } catch {
            localState = .unloaded
            throw error
        }
    }

    func transcribe(_ samples: [Float]) async throws -> Recognized {
        if let missing { throw AIError(message: missing) }
        let config = store.config
        let start = ContinuousClock.now
        let vocabulary = store.speechVocabulary
        let engine = title
        var text = ""
        switch config.speech {
        case nil: break
        case .qwen(let folder):
            uses += 1
            defer { uses -= 1; scheduleUnload() }
            try await loadQwen(folder)
            let name = config.language.flatMap { Self.qwenLanguages[$0] }
            let context: String? = if case .qwen(let value) = vocabulary { value } else { nil }
            text = try await qwen.transcribe(samples, language: name, terms: config.terms, context: context).text
        case .apple:
            guard #available(macOS 26.0, *) else { break }
            text = try await AppleSpeech.transcribe(samples, language: config.language)
        case .cloud(let choice):
            guard let service = config.service(choice.serviceID) else { break }
            let seconds = Double(samples.count) / 16_000
            text = try await AIClient(service).transcribe(
                wav: Self.wav(samples), model: choice.model, language: config.language, vocabulary: vocabulary, timeout: 20 + seconds
            )
        }
        return Recognized(text: text.trimmingCharacters(in: .whitespacesAndNewlines), engine: engine, milliseconds: (ContinuousClock.now - start).ms)
    }

    func unload() {
        unloadTask?.cancel()
        localState = .unloaded
        Task { await qwen.unload() }
    }

    private func scheduleUnload() {
        unloadTask?.cancel()
        let minutes = store.config.unloadAfterMinutes
        guard uses == 0, minutes > 0 else { return }
        unloadTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(minutes * 60), tolerance: .seconds(10))
            guard !Task.isCancelled, let self, self.uses == 0 else { return }
            self.unload()
        }
    }

    static let languages: [(code: String, title: String)] = [("zh", "中文"), ("ja", "日语"), ("en", "英语"), ("ko", "韩语"), ("yue", "粤语")]
    private static let qwenLanguages = ["zh": "Chinese", "ja": "Japanese", "en": "English", "ko": "Korean", "yue": "Cantonese"]

    /// 16 kHz mono PCM16.
    nonisolated static func wav(_ samples: [Float]) -> Data {
        var data = Data(capacity: 44 + samples.count * 2)
        func add<T: FixedWidthInteger>(_ value: T) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        let bytes = UInt32(samples.count * 2)
        data.append(Data("RIFF".utf8)); add(36 + bytes); data.append(Data("WAVEfmt ".utf8))
        add(UInt32(16)); add(UInt16(1)); add(UInt16(1)); add(UInt32(16_000)); add(UInt32(32_000)); add(UInt16(2)); add(UInt16(16))
        data.append(Data("data".utf8)); add(bytes)
        for s in samples { add(Int16(max(-1, min(1, s)) * 32_767)) }
        return data
    }

    /// Any audio file as 16 kHz mono samples, for kept recordings.
    nonisolated static func samples(from url: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: url)
        let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { return [] }
        try file.read(into: input)
        if file.processingFormat == target { return Array(UnsafeBufferPointer(start: input.floatChannelData![0], count: Int(input.frameLength))) }
        let capacity = AVAudioFrameCount(Double(input.frameLength) * 16_000 / file.processingFormat.sampleRate) + 1024
        guard let converter = AVAudioConverter(from: file.processingFormat, to: target),
              let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return [] }
        nonisolated(unsafe) var fed = false
        nonisolated(unsafe) let once = input
        converter.convert(to: output, error: nil) { _, status in
            if fed { status.pointee = .endOfStream; return nil }
            fed = true
            status.pointee = .haveData
            return once
        }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }
}

extension Duration {
    var ms: Int { Int(components.seconds * 1000 + components.attoseconds / 1_000_000_000_000_000) }
}
