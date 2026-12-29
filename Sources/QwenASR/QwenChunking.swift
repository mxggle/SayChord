// Ported from TypeWhisper (GPL-3.0-or-later), Qwen3Plugin.swift @ d6dd6b7c.
import Foundation

struct QwenChunkGeneration: Equatable {
    let text: String
    let language: String?
    let generatedTokenCount: Int
}

struct QwenChunkTranscript: Equatable {
    let text: String
    let language: String?
    /// The language of the chunk that ends the text.
    let finalLanguage: String?
}

enum QwenChunkTranscriptionError: LocalizedError, Equatable {
    case incomplete

    var errorDescription: String? {
        "Qwen3 ASR could not complete the entire audio because a chunk reached the model output limit."
    }
}

enum QwenChunkLayout {
    /// mlx-audio-swift's splitter cuts at the quietest point within this distance of each
    /// chunk boundary, so a chunk can already be this much longer than its nominal length.
    static let maximumMergedTailDuration = 5.0

    /// The start sample of each chunk to transcribe: the splitter's starts, without the last
    /// one when less than `maximumMergedTailDuration` of audio follows it.
    ///
    /// When the audio ends within reach of a cut, the quietest point is usually the silence
    /// TypeWhisper appends to a recording, which left a last chunk of a fraction of a second
    /// without speech. Qwen3 wrote "Ah." or "Oui." for it at the end of 30 to 35 second French
    /// dictations (#2127). Keeping the piece in the chunk before it loses no audio, and that
    /// chunk stays under 40 seconds.
    static func chunkStarts(splitterStarts: [Int], totalSamples: Int, sampleRate: Int) -> [Int] {
        guard splitterStarts.count >= 2, let lastStart = splitterStarts.last else { return splitterStarts }
        let tailDuration = Double(totalSamples - lastStart) / Double(sampleRate)
        guard tailDuration < maximumMergedTailDuration else { return splitterStarts }
        return Array(splitterStarts.dropLast())
    }
}

enum QwenChunkTranscriber {
    static func transcribe<Chunk>(
        primaryChunks: [Chunk],
        primaryTokenLimit: Int,
        fallbackTokenLimit: Int,
        makeFallbackChunks: (Chunk) -> [Chunk],
        speechSeconds: (Chunk) -> Double = { _ in 0 },
        generatePrimary: (Chunk) -> QwenChunkGeneration,
        generateFallback: (Chunk) -> QwenChunkGeneration
    ) throws -> QwenChunkTranscript {
        var chunkTexts: [String] = []
        var chunkLanguages: [String?] = []
        var chunkFinalLanguages: [String?] = []

        for chunk in primaryChunks {
            try Task.checkCancellation()
            let primary = generatePrimary(chunk)
            let primaryReachedLimit = primary.generatedTokenCount >= primaryTokenLimit
            let primaryLooped = !primaryReachedLimit && QwenTranscriptGuard.isLikelyLooped(primary.text)
            // Qwen3 ASR sometimes ends a chunk after its first word or two (#2127).
            let primaryCutShort = !primaryReachedLimit && !primaryLooped
                && QwenTranscriptGuard.isLikelyCutShort(primary.text, speechSeconds: speechSeconds(chunk))

            guard primaryReachedLimit || primaryLooped || primaryCutShort else {
                chunkTexts.append(primary.text)
                chunkLanguages.append(primary.language)
                chunkFinalLanguages.append(primary.language)
                continue
            }

            let fallback = try transcribeFallbackChunks(
                makeFallbackChunks(chunk),
                tokenLimit: fallbackTokenLimit,
                generate: generateFallback
            )

            if primaryCutShort {
                // A retry is only worth taking when it recovers clearly more text. Otherwise
                // keep the primary transcript instead of failing a dictation that may be fine.
                let recovered = !fallback.reachedTokenLimit
                    && !QwenTranscriptGuard.isLikelyLooped(fallback.transcript.text)
                    && QwenTranscriptGuard.recoversCutShortTranscript(
                        primary: primary.text,
                        fallback: fallback.transcript.text
                    )
                chunkTexts.append(recovered ? fallback.transcript.text : primary.text)
                chunkLanguages.append(recovered ? fallback.transcript.language : primary.language)
                chunkFinalLanguages.append(recovered ? fallback.transcript.finalLanguage : primary.language)
            } else if primaryReachedLimit {
                guard !fallback.reachedTokenLimit, !fallback.transcript.text.isEmpty else {
                    throw QwenChunkTranscriptionError.incomplete
                }
                chunkTexts.append(fallback.transcript.text)
                chunkLanguages.append(fallback.transcript.language)
                chunkFinalLanguages.append(fallback.transcript.finalLanguage)
            } else if fallback.reachedTokenLimit || fallback.transcript.text.isEmpty {
                throw QwenChunkTranscriptionError.incomplete
            } else if QwenTranscriptGuard.isLikelyLooped(fallback.transcript.text) {
                let preferred = QwenTranscriptGuard.preferredTranscript(
                    primary: primary.text,
                    fallback: fallback.transcript.text
                )
                // The languages follow the text that was kept.
                let keptPrimary = preferred == primary.text
                chunkTexts.append(preferred)
                chunkLanguages.append(
                    keptPrimary ? primary.language ?? fallback.transcript.language : fallback.transcript.language
                )
                chunkFinalLanguages.append(
                    keptPrimary ? primary.language ?? fallback.transcript.finalLanguage : fallback.transcript.finalLanguage
                )
            } else {
                chunkTexts.append(fallback.transcript.text)
                chunkLanguages.append(fallback.transcript.language)
                chunkFinalLanguages.append(fallback.transcript.finalLanguage)
            }
        }

        return makeTranscript(texts: chunkTexts, languages: chunkLanguages, finalLanguages: chunkFinalLanguages)
    }

    private static func transcribeFallbackChunks<Chunk>(
        _ chunks: [Chunk],
        tokenLimit: Int,
        generate: (Chunk) -> QwenChunkGeneration
    ) throws -> (transcript: QwenChunkTranscript, reachedTokenLimit: Bool) {
        var texts: [String] = []
        var languages: [String?] = []
        var reachedTokenLimit = false

        for chunk in chunks {
            try Task.checkCancellation()
            let output = generate(chunk)
            texts.append(output.text)
            languages.append(output.language)
            reachedTokenLimit = reachedTokenLimit || output.generatedTokenCount >= tokenLimit
        }

        return (
            makeTranscript(texts: texts, languages: languages, finalLanguages: languages),
            reachedTokenLimit
        )
    }

    private static func makeTranscript(
        texts: [String],
        languages: [String?],
        finalLanguages: [String?]
    ) -> QwenChunkTranscript {
        let kept = QwenTranscriptGuard.chunkIndicesWithoutArtifacts(texts, languages: languages)
        let keptWithText = kept.filter { !texts[$0].isEmpty }
        var keptTexts = texts
        // The chunk that ends the text knows its own language, so it decides whether its last
        // sentence is a hesitation sound.
        if let last = keptWithText.last {
            keptTexts[last] = QwenTranscriptGuard.removingTrailingHesitation(
                from: texts[last],
                chunkLanguageName: languages[last],
                finalLanguageName: finalLanguages[last]
            )
        }
        return QwenChunkTranscript(
            text: joinedTranscript(kept.map { keptTexts[$0] }),
            // A dropped or empty chunk must not lend its language to the text that stays.
            language: mergedLanguage(keptWithText.map { languages[$0] }),
            finalLanguage: keptWithText.last.flatMap { finalLanguages[$0] }
        )
    }

    private static func joinedTranscript(_ texts: [String]) -> String {
        texts
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func mergedLanguage(_ languages: [String?]) -> String? {
        var seen: Set<String> = []
        var merged: [String] = []

        for language in languages {
            guard let language = language?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !language.isEmpty,
                  seen.insert(language).inserted else {
                continue
            }
            merged.append(language)
        }

        return merged.isEmpty ? nil : merged.joined(separator: ",")
    }
}

// MARK: - QwenSpeechActivity

/// Estimates how much of a chunk is speech, so a transcript that is far too short for it
/// can be retried. Frames count as speech when they stand clearly above the chunk's own
/// noise floor, which keeps the estimate independent of microphone gain.
enum QwenSpeechActivity {
    private static let frameSeconds = 0.03
    private static let noiseFloorPercentile = 0.1
    /// Steady noise varies by far less than this between frames, while speech a few decibels
    /// above it still crosses it.
    private static let speechToNoiseRatio: Float = 2
    /// About -50 dBFS: quieter frames are silence even in a perfectly quiet room.
    private static let minimumSpeechRMS: Float = 0.003

    static func speechSeconds(in samples: [Float], sampleRate: Int) -> Double {
        let frameLength = max(1, Int(Double(sampleRate) * frameSeconds))
        let frameCount = samples.count / frameLength
        guard frameCount > 0 else { return 0 }

        var frameRMS = [Float](repeating: 0, count: frameCount)
        samples.withUnsafeBufferPointer { buffer in
            for frame in 0..<frameCount {
                var sum: Float = 0
                for sample in buffer[(frame * frameLength)..<((frame + 1) * frameLength)] {
                    sum += sample * sample
                }
                frameRMS[frame] = (sum / Float(frameLength)).squareRoot()
            }
        }

        let noiseFloor = frameRMS.sorted()[Int(Double(frameCount - 1) * noiseFloorPercentile)]
        let threshold = max(minimumSpeechRMS, noiseFloor * speechToNoiseRatio)
        let speechFrames = frameRMS.reduce(0) { $0 + ($1 > threshold ? 1 : 0) }
        return Double(speechFrames) * Double(frameLength) / Double(sampleRate)
    }
}

// MARK: - QwenTranscriptGuard (Loop Detection)

enum QwenTranscriptGuard {
    /// Hesitation sounds Qwen3 ASR writes for a breath, a click or the silence at the end of
    /// a recording (#2127). Only sounds without a meaning of their own, so dropping one that
    /// stands alone as the last sentence loses nothing. Sounds that are words in another
    /// language, such as Portuguese "um" (one), count only for their own language.
    private static let universalInterjections: Set<String> = ["ah", "hm", "hmm", "mmh"]
    private static let interjectionsByLanguage: [String: Set<String>] = [
        "english": ["uh", "um"],
        "french": ["euh", "heu", "hum"],
        "german": ["äh", "ähm"],
    ]

    private static func interjections(for languageName: String?) -> Set<String> {
        languageNames(in: languageName).reduce(into: universalInterjections) { result, name in
            result.formUnion(interjectionsByLanguage[name] ?? [])
        }
    }

    /// Dictation yields 10 to 15 letters per second of speech in Latin scripts and about 4
    /// characters per second in Chinese. A transcript below 2 is missing most of its chunk.
    private static let minimumLettersPerSpeechSecond = 2.0
    private static let minimumSpeechSecondsForCutShortCheck = 5.0
    /// A primary chunk lasts at most 35 s, so a transcript this long is never cut short.
    private static let lettersNeverCutShort = 80

    static func isLikelyCutShort(_ text: String, speechSeconds: @autoclosure () -> Double) -> Bool {
        let letters = letterCount(in: text)
        guard letters < lettersNeverCutShort else { return false }
        let seconds = speechSeconds()
        guard seconds >= minimumSpeechSecondsForCutShortCheck else { return false }
        return Double(letters) < seconds * minimumLettersPerSpeechSecond
    }

    static func recoversCutShortTranscript(primary: String, fallback: String) -> Bool {
        let primaryLetters = letterCount(in: primary)
        return letterCount(in: fallback) >= max(primaryLetters * 2, primaryLetters + 10)
    }

    /// The chunks to keep: a chunk that only holds a hesitation sound, such as the "Ah." Qwen3
    /// ASR writes for a short last chunk, is left out as long as another chunk carries text.
    static func chunkIndicesWithoutArtifacts(_ texts: [String], languages: [String?]) -> [Int] {
        let kept = texts.indices.filter { index in
            let language = languages.indices.contains(index) ? languages[index] : nil
            return !isArtifactOnly(texts[index], languageName: language)
        }
        return kept.contains { !texts[$0].isEmpty } ? kept : Array(texts.indices)
    }

    /// Removes a hesitation sound that stands alone as the last sentence of a chunk, as in
    /// "… fichier. Ah.". A chunk of hesitation sounds only, such as "Ah. Hmm.", stays as it is.
    /// A retried chunk can hold pieces in several languages: the whole chunk is checked against
    /// all of them, its last sentence only against the language of the piece that ends it.
    static func removingTrailingHesitation(
        from text: String,
        chunkLanguageName: String?,
        finalLanguageName: String?
    ) -> String {
        let artifactPattern = #"[.!?…]\s+(\p{L}+)\s*[.!?…]*$"#
        guard !isArtifactOnly(text, languageName: chunkLanguageName),
              let artifactRange = text.range(of: artifactPattern, options: .regularExpression),
              isArtifactOnly(String(text[artifactRange].dropFirst()), languageName: finalLanguageName) else {
            return text
        }

        // Keep the punctuation that closed the sentence before the artifact.
        return String(text[...artifactRange.lowerBound])
    }

    static func removingLikelyTrailingArtifact(from text: String, languageName: String?) -> String {
        guard isFrench(languageName) else { return text }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return text }

        let withoutOui = removingTrailingOuiArtifact(from: trimmed)
        return withoutOui == trimmed ? text : withoutOui
    }

    private static func isArtifactOnly(_ text: String, languageName: String?) -> Bool {
        let textWords = words(in: text)
        let interjections = interjections(for: languageName)
        return !textWords.isEmpty && textWords.allSatisfy(interjections.contains)
    }

    private static func letterCount(in text: String) -> Int {
        text.unicodeScalars.reduce(0) { count, scalar in
            count + (scalar.properties.isAlphabetic || scalar.properties.numericType != nil ? 1 : 0)
        }
    }

    private static func removingTrailingOuiArtifact(from text: String) -> String {
        let artifactPattern = #"(?i)[.!?;:]\s+oui[.!?]*$"#
        guard let artifactRange = text.range(of: artifactPattern, options: .regularExpression) else {
            return removingBareTrailingOuiArtifact(from: text) ?? text
        }

        let artifact = String(text[artifactRange])
        guard let punctuation = artifact.first else { return text }

        let prefix = text[..<artifactRange.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.isEmpty else { return text }

        return "\(prefix)\(punctuation)"
    }

    private static func removingBareTrailingOuiArtifact(from text: String) -> String? {
        let artifactPattern = #"(?i)(?:,\s+|\s+)oui[.!?]*$"#
        guard let artifactRange = text.range(of: artifactPattern, options: .regularExpression) else {
            return nil
        }

        let prefix = text[..<artifactRange.lowerBound]
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let prefixWords = words(in: String(prefix))
        guard prefixWords.count >= 4, prefixWords.last != "que" else {
            return nil
        }

        return String(prefix)
    }

    static func isLikelyLooped(_ text: String) -> Bool {
        let words = words(in: text)
        guard words.count >= 16 else { return false }

        let metrics = LoopMetrics(words: words)
        let dominantShare = Double(metrics.maxFrequency) / Double(words.count)

        if metrics.longestRun >= 7 { return true }
        if dominantShare >= 0.5, metrics.uniqueRatio <= 0.3 { return true }
        if metrics.hasRepeatedNGram(n: 3, minRepeats: 5), metrics.uniqueRatio <= 0.45 { return true }
        return false
    }

    static func preferredTranscript(primary: String, fallback: String) -> String {
        let primaryMetrics = LoopMetrics(words: words(in: primary))
        let fallbackMetrics = LoopMetrics(words: words(in: fallback))
        let primaryScore = primaryMetrics.qualityScore
        let fallbackScore = fallbackMetrics.qualityScore

        if primaryScore == fallbackScore {
            return primary.count <= fallback.count ? primary : fallback
        }
        return primaryScore >= fallbackScore ? primary : fallback
    }

    private static func words(in text: String) -> [String] {
        text
            .lowercased()
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber && $0 != "'" })
            .map(String.init)
    }

    private static func isFrench(_ languageName: String?) -> Bool {
        languageNames(in: languageName).contains("french")
    }

    /// The lowercased Qwen language names in a name such as "French" or "French,English".
    private static func languageNames(in languageName: String?) -> [String] {
        (languageName ?? "")
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
    }

    private struct LoopMetrics {
        let words: [String]
        let uniqueRatio: Double
        let maxFrequency: Int
        let longestRun: Int

        init(words: [String]) {
            self.words = words
            if words.isEmpty {
                uniqueRatio = 0
                maxFrequency = 0
                longestRun = 0
                return
            }

            var counts: [String: Int] = [:]
            counts.reserveCapacity(words.count)
            var currentRun = 0
            var lastWord: String?
            var bestRun = 0

            for word in words {
                counts[word, default: 0] += 1
                if word == lastWord {
                    currentRun += 1
                } else {
                    currentRun = 1
                    lastWord = word
                }
                if currentRun > bestRun {
                    bestRun = currentRun
                }
            }

            uniqueRatio = Double(counts.count) / Double(words.count)
            maxFrequency = counts.values.max() ?? 0
            longestRun = bestRun
        }

        var qualityScore: Double {
            guard !words.isEmpty else { return -Double.greatestFiniteMagnitude }
            let runPenalty = Double(longestRun) / Double(words.count)
            let dominancePenalty = Double(maxFrequency) / Double(words.count)
            return uniqueRatio - runPenalty - dominancePenalty
        }

        func hasRepeatedNGram(n: Int, minRepeats: Int) -> Bool {
            guard n > 0, words.count >= n * minRepeats else { return false }
            var counts: [String: Int] = [:]
            counts.reserveCapacity(words.count / n)
            let limit = words.count - n
            for index in 0...limit {
                let key = words[index..<(index + n)].joined(separator: " ")
                counts[key, default: 0] += 1
                if counts[key, default: 0] >= minRepeats {
                    return true
                }
            }
            return false
        }
    }
}
