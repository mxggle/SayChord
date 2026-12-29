import Foundation
import MLX
import MLXAudioCore
import MLXAudioSTT

public struct QwenResult: Sendable {
    public let text: String
    public let language: String?
}

public enum QwenEngineError: LocalizedError {
    case notLoaded
    public var errorDescription: String? { "本地模型还没有载入" }
}

/// Loads one Qwen3-ASR model, transcribes, and frees it again. All MLX work runs on one queue.
public actor QwenEngine {
    private let queue = DispatchSerialQueue(label: "typewhisper-lite.qwen", qos: .userInitiated)
    public nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var model: Qwen3ASRModel?
    private var loadedDirectory: URL?
    private var loading: (directory: URL, task: Task<Void, Error>)?
    private var generation = 0
    private var usedRuntime = false

    private static let primary = STTGenerateParameters(maxTokens: 2048, temperature: 0, language: nil, chunkDuration: 30, minChunkDuration: 1)
    private static let fallback = STTGenerateParameters(maxTokens: 1536, temperature: 0, language: nil, chunkDuration: 15, minChunkDuration: 1)
    private static let sampleRate = 16_000

    public init() {}

    public var isLoaded: Bool { model != nil }

    /// A second call for the same folder waits for the running load instead of loading twice.
    public func load(_ directory: URL) async throws {
        if model != nil, loadedDirectory == directory { return }
        if let loading, loading.directory == directory { return try await loading.task.value }
        release()
        generation += 1
        let current = generation
        let task = Task { try await self.performLoad(directory, generation: current) }
        loading = (directory, task)
        defer { if generation == current { loading = nil } }
        try await task.value
    }

    private func performLoad(_ directory: URL, generation current: Int) async throws {
        usedRuntime = true
        let loaded = try await Qwen3ASRModel.fromModelDirectory(directory)
        guard generation == current else { throw CancellationError() }
        model = loaded
        loadedDirectory = directory
    }

    public func unload() {
        generation += 1
        loading = nil
        release()
    }

    private func release() {
        model = nil
        loadedDirectory = nil
        guard usedRuntime else { return }
        Stream.gpu.synchronize()
        Memory.clearCache()
    }

    /// `terms` are names the model should prefer when it hears something close to them.
    public func transcribe(_ samples: [Float], language: String?, terms: [String], context: String? = nil) throws -> QwenResult {
        guard let model else { throw QwenEngineError.notLoaded }
        defer { Memory.clearCache() }
        let context = context ?? Self.context(terms: terms)
        let transcript = try QwenChunkTranscriber.transcribe(
            primaryChunks: Self.chunks(MLXArray(samples), Self.primary),
            primaryTokenLimit: Self.primary.maxTokens,
            fallbackTokenLimit: Self.fallback.maxTokens,
            makeFallbackChunks: { Self.chunks($0, Self.fallback) },
            speechSeconds: { QwenSpeechActivity.speechSeconds(in: $0.asArray(Float.self), sampleRate: Self.sampleRate) },
            generatePrimary: { Self.generate(model, $0, Self.primary, context, language) },
            // Without the terms: they are one of the possible reasons for a failed first try.
            generateFallback: { Self.generate(model, $0, Self.fallback, Self.context(terms: []), language) }
        )
        return QwenResult(text: transcript.text, language: transcript.language ?? language)
    }

    static func context(terms: [String]) -> String {
        let base = "Transcribe only words that are spoken in the audio. Do not append acknowledgements, continuations, or filler words after speech ends."
        return terms.isEmpty ? base : "\(base)\nTechnical terms: \(terms.joined(separator: ", "))."
    }

    private static func chunks(_ audio: MLXArray, _ params: STTGenerateParameters) -> [MLXArray] {
        let chunks = splitAudioIntoChunks(audio, sampleRate: sampleRate, chunkDuration: params.chunkDuration, minChunkDuration: params.minChunkDuration)
        let total = audio.dim(0)
        let starts = QwenChunkLayout.chunkStarts(
            splitterStarts: chunks.map { Int(($0.1 * Float(sampleRate)).rounded()) }, totalSamples: total, sampleRate: sampleRate
        )
        guard starts.count < chunks.count, let last = starts.last else { return chunks.map(\.0) }
        return chunks.prefix(starts.count - 1).map(\.0) + [audio[last..<total]]
    }

    private static func generate(
        _ model: Qwen3ASRModel, _ audio: MLXArray, _ params: STTGenerateParameters, _ context: String, _ language: String?
    ) -> QwenChunkGeneration {
        // The audio is already split; a long chunkDuration keeps the library from splitting again.
        let output = model.generate(
            audio: audio, maxTokens: params.maxTokens, temperature: params.temperature, context: context,
            language: language, chunkDuration: 1_200, minChunkDuration: params.minChunkDuration
        )
        let text = output.text.replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return QwenChunkGeneration(text: text, language: output.language, generatedTokenCount: output.generationTokens)
    }
}

/// Seconds of audible speech, used to skip empty recordings before any model runs.
public func estimatedSpeechSeconds(_ samples: [Float]) -> Double {
    QwenSpeechActivity.speechSeconds(in: samples, sampleRate: 16_000)
}
