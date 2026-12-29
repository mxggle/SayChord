import Combine
import Foundation

enum ServiceKind: String, Codable, CaseIterable, Identifiable {
    case openAI, gemini, anthropic, groq, ollama, lmStudio, custom

    var id: String { rawValue }

    var title: String {
        switch self {
        case .openAI: "OpenAI"
        case .gemini: "Gemini"
        case .anthropic: "Anthropic"
        case .groq: "Groq"
        case .ollama: "Ollama（本机）"
        case .lmStudio: "LM Studio（本机）"
        case .custom: "OpenAI 兼容"
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .openAI: "https://api.openai.com/v1"
        case .gemini: "https://generativelanguage.googleapis.com/v1beta/openai"
        case .anthropic: "https://api.anthropic.com/v1"
        case .groq: "https://api.groq.com/openai/v1"
        case .ollama: "http://localhost:11434/v1"
        case .lmStudio: "http://localhost:1234/v1"
        case .custom: ""
        }
    }

    var canTranscribe: Bool {
        switch self {
        case .openAI, .gemini, .groq, .custom: true
        case .anthropic, .ollama, .lmStudio: false
        }
    }
}

struct AIService: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: ServiceKind
    var name: String
    var baseURL: String
    var models: [String] = []
    var enabled = true

    init(kind: ServiceKind) {
        self.kind = kind
        name = kind.title
        baseURL = kind.defaultBaseURL
    }

    /// Only the identity is required; everything a later version adds gets its default.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        kind = (try? c.decode(ServiceKind.self, forKey: .kind)) ?? .custom
        name = try c.decode(String.self, forKey: .name)
        baseURL = try c.decode(String.self, forKey: .baseURL)
        models = (try? c.decode([String].self, forKey: .models)) ?? []
        enabled = (try? c.decode(Bool.self, forKey: .enabled)) ?? true
    }

    var host: String { URL(string: baseURL)?.host() ?? baseURL }

    /// Whether requests stay on this Mac.
    var isLocal: Bool { ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host) }
}

struct ModelChoice: Codable, Hashable {
    var serviceID: UUID
    var model: String
}

enum SpeechChoice: Codable, Hashable {
    case qwen(folder: String)
    case apple
    case cloud(ModelChoice)
}

struct Correction: Codable, Identifiable, Hashable {
    var id = UUID()
    var wrong: String
    var right: String
}

/// Everything the user can set. API keys are not here, they live in the Keychain.
struct Config: Codable {
    var speech: SpeechChoice?
    /// ISO code, nil = detect automatically.
    var language: String?
    var services: [AIService] = []
    var defaultModel: ModelChoice?
    var actions: [Action] = Action.presets
    /// Off until the user turns it on: local text must not reach a cloud service by itself.
    var cleansDictation = false
    var dictationActionID: UUID? = Action.presets.first?.id
    var terms: [String] = []
    var usesVocabularyPack = false
    var corrections: [Correction] = []
    var correctionMemory = CorrectionMemory()
    var preservesClipboard = true
    var playsSounds = true
    var dictationTone = DictationTone.felt
    var pausesMedia = false
    var unloadAfterMinutes = 10
    var historyDays = 30
    var finishedSetup = false
    /// Parts of the file that could not be read. Not saved.
    var damaged: [String] = []

    private enum CodingKeys: String, CodingKey {
        case speech, language, services, defaultModel, actions, cleansDictation, dictationActionID, terms, corrections
        case preservesClipboard, playsSounds, dictationTone, pausesMedia, unloadAfterMinutes, historyDays, finishedSetup, correctionMemory
        // Retain build 6's key so an upgrade or rollback keeps the switch.
        case usesVocabularyPack = "usesGPTVocabulary"
    }

    /// One damaged entry must not take the rest of the list with it.
    private struct Lenient<T: Decodable>: Decodable {
        let value: T?
        init(from decoder: Decoder) throws { value = try? T(from: decoder) }
    }

    init() {}

    init(damagedFile: ()) { damaged = ["全部"] }

    /// Missing keys keep their defaults, so a newer version can read an older file. A damaged value
    /// only resets itself.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        var damaged: [String] = []
        func read<T: Decodable>(_ key: CodingKeys, _ value: inout T) {
            do { if let stored = try c.decodeIfPresent(T.self, forKey: key) { value = stored } } catch { damaged.append(key.rawValue) }
        }
        func readOptional<T: Decodable>(_ key: CodingKeys, _ value: inout T?) {
            guard c.contains(key) else { return }
            do { value = try c.decodeIfPresent(T.self, forKey: key) } catch { damaged.append(key.rawValue) }
        }
        func readList<T: Decodable>(_ key: CodingKeys, _ value: inout [T]) {
            var stored: [Lenient<T>]?
            readOptional(key, &stored)
            guard let stored else { return }
            value = stored.compactMap(\.value)
            if value.count < stored.count { damaged.append(key.rawValue) }
        }
        readOptional(.speech, &speech)
        readOptional(.language, &language)
        readOptional(.defaultModel, &defaultModel)
        readOptional(.dictationActionID, &dictationActionID)
        readList(.services, &services)
        readList(.actions, &actions)
        read(.cleansDictation, &cleansDictation)
        read(.terms, &terms)
        read(.usesVocabularyPack, &usesVocabularyPack)
        if !c.contains(.usesVocabularyPack), case .cloud(let choice) = speech,
           let service = service(choice.serviceID), SpeechVocabulary.supportsKeywords(service, model: choice.model),
           terms.contains(VocabularyPack.legacyEntry) {
            terms.removeAll { $0 == VocabularyPack.legacyEntry }
            usesVocabularyPack = true
        }
        readList(.corrections, &corrections)
        read(.correctionMemory, &correctionMemory)
        read(.preservesClipboard, &preservesClipboard)
        read(.playsSounds, &playsSounds)
        read(.dictationTone, &dictationTone)
        read(.pausesMedia, &pausesMedia)
        read(.unloadAfterMinutes, &unloadAfterMinutes)
        read(.historyDays, &historyDays)
        read(.finishedSetup, &finishedSetup)
        self.damaged = damaged
    }

    func service(_ id: UUID) -> AIService? { services.first { $0.id == id && $0.enabled } }

    /// The service and model an action uses, or nil when nothing usable is set.
    func model(for action: Action) -> (service: AIService, model: String)? {
        guard let choice = action.model ?? defaultModel, !choice.model.isEmpty,
              let service = service(choice.serviceID) else { return nil }
        return (service, choice.model)
    }

    /// The service that receives dictated text when cleanup is on.
    var dictationTarget: AIService? {
        actions.first { $0.id == dictationActionID && $0.enabled }.flatMap { model(for: $0)?.service }
    }

    /// Applied to plain dictation, nil when AI cleanup is off.
    var dictationAction: Action? {
        guard cleansDictation, let dictationActionID else { return nil }
        return actions.first { $0.id == dictationActionID && $0.enabled }
    }
}

@MainActor
final class Store: ObservableObject {
    @Published var config: Config {
        didSet {
            if config.speech != oldValue.speech || config.services != oldValue.services ||
                config.terms != oldValue.terms || config.usesVocabularyPack != oldValue.usesVocabularyPack {
                speechVocabulary = .prepare(config)
            }
            save()
        }
    }
    private(set) var speechVocabulary: SpeechVocabulary = .none
    /// Set when the file could not be read; the unreadable file is kept next to the new one.
    private(set) var loadProblem: String?
    private let url: URL

    init(directory: URL = AppConstants.appSupportDirectory) {
        url = directory.appendingPathComponent("config.json")
        defer { speechVocabulary = .prepare(config) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard FileManager.default.fileExists(atPath: url.path) else { config = Config(); return }
        config = (try? JSONDecoder().decode(Config.self, from: Data(contentsOf: url))) ?? Config(damagedFile: ())
        guard !config.damaged.isEmpty else { return }
        // The next save replaces the file, so the original goes next to it first.
        let backup = directory.appendingPathComponent("config.unreadable-\(Int(Date().timeIntervalSince1970)).json")
        do { try FileManager.default.moveItem(at: url, to: backup) } catch { try? FileManager.default.copyItem(at: url, to: backup) }
        loadProblem = "有些设置无法读取（\(config.damaged.joined(separator: "、"))），已恢复默认。原文件保留为 \(backup.lastPathComponent)。"
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try? encoder.encode(config).write(to: url, options: .atomic)
    }
}
