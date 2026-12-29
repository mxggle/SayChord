import Foundation

/// A data-only plug-in. It cannot run code or see audio, corrections, history or credentials.
struct VocabularyPack {
    let title: String
    let words: [String]

    // Keep the native GPT order intact. Shorten Qwen's prompt and separate
    // the easily confused Typeless and TypeWhisper Lite names.
    let localWords: [String]
    static let development = Self(
        title: "开发词包",
        words: ["TypeWhisper Lite", "Typeless", "Whisper", "Supabase", "GitHub", "Figma", "Codex", "Claude Code", "SwiftUI"],
        localWords: ["Typeless", "Supabase", "Figma", "SwiftUI", "Whisper", "TypeWhisper Lite"]
    )

    // The exact removable entry used before native keyword support.
    static let legacyEntry = "中日英混合的软件开发听写，可能提及 TypeWhisper Lite, Typeless, Whisper, Supabase, GitHub, Figma, Codex, Claude Code, SwiftUI。"

    /// Keep the same order, spelling and limits as the original GPT keyword path.
    func keywords(terms: [String], local: Bool = false) -> [String] {
        var seen = Set<String>(), hints = [String]()
        for raw in terms + (local ? localWords : words) {
            guard !raw.contains(where: { $0.isNewline || $0 == "<" || $0 == ">" }) else { continue }
            let term = raw.trimmingCharacters(in: .whitespaces)
            guard !term.isEmpty, term.count <= 80, seen.insert(term.lowercased()).inserted else { continue }
            hints.append(term)
            if hints.count == 64 { break }
        }
        return hints
    }
}

/// Prepared on settings changes. The recorder never has to load or format a pack.
enum SpeechVocabulary: Equatable {
    case none
    case keywords([String])
    case prompt(String)
    case qwen(String)

    static func supportsKeywords(_ service: AIService, model: String) -> Bool {
        let url = service.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = ServiceKind.openAI.defaultBaseURL
        return model == "gpt-transcribe" && service.kind == .openAI && service.enabled &&
            (url == endpoint || url == endpoint + "/")
    }

    static func prepare(_ config: Config) -> Self {
        let pack: VocabularyPack? = config.usesVocabularyPack ? .development : nil
        switch config.speech {
        case .qwen:
            // Pass a compact vocabulary in the same inference. With no pack, preserve Qwen's
            // existing dictation prompt and normal personal dictionary via the engine.
            guard let pack else { return .none }
            return .qwen("术语：" + pack.keywords(terms: config.terms, local: true).joined(separator: "、"))
        case .cloud(let choice):
            guard let service = config.service(choice.serviceID), service.kind.canTranscribe,
                  !choice.model.isEmpty else { return .none }
            let words = pack?.keywords(terms: config.terms) ?? config.terms
            if pack != nil && supportsKeywords(service, model: choice.model) { return .keywords(words) }
            return words.isEmpty ? .none : .prompt(words.joined(separator: ", "))
        case .apple, nil:
            return .none
        }
    }
}
