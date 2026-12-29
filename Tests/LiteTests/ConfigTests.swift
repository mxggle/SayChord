import XCTest
@testable import Lite

@MainActor
final class ConfigTests: XCTestCase {
    private func write(_ text: String, in directory: URL) throws {
        try Data(text.utf8).write(to: directory.appendingPathComponent("config.json"))
    }

    func testSavedSettingsAreReadBack() throws {
        let directory = try makeTemporaryDirectory()
        var service = AIService(kind: .openAI)
        service.models = ["m1"]
        let store = Store(directory: directory)
        store.config.services = [service]
        store.config.defaultModel = ModelChoice(serviceID: service.id, model: "m1")
        store.config.speech = .qwen(folder: "f")
        store.config.language = "ja"
        store.config.terms = ["Supabase"]
        store.config.corrections = [Correction(wrong: "a", right: "b")]
        store.config.cleansDictation = true
        store.config.pausesMedia = true
        store.config.historyDays = 0

        let loaded = Store(directory: directory)
        XCTAssertNil(loaded.loadProblem)
        XCTAssertEqual(loaded.config.services, [service])
        XCTAssertEqual(loaded.config.defaultModel, store.config.defaultModel)
        XCTAssertEqual(loaded.config.speech, .qwen(folder: "f"))
        XCTAssertEqual(loaded.config.language, "ja")
        XCTAssertEqual(loaded.config.terms, ["Supabase"])
        XCTAssertEqual(loaded.config.corrections, store.config.corrections)
        XCTAssertTrue(loaded.config.cleansDictation)
        XCTAssertTrue(loaded.config.pausesMedia)
        XCTAssertEqual(loaded.config.historyDays, 0)
    }

    func testMediaPauseRequiresOptIn() throws {
        XCTAssertFalse(Config().pausesMedia)
        let folder = try makeTemporaryDirectory()
        try write(#"{"playsSounds":false}"#, in: folder)
        let store = Store(directory: folder)
        XCTAssertFalse(store.config.pausesMedia)
        store.config.pausesMedia = true
        store.config.pausesMedia = false
        XCTAssertFalse(Store(directory: folder).config.pausesMedia)
    }

    func testMissingKeysKeepDefaultsAndStoredValuesStay() throws {
        let directory = try makeTemporaryDirectory()
        try write(#"{"terms":["x"],"historyDays":7}"#, in: directory)
        let store = Store(directory: directory)
        XCTAssertNil(store.loadProblem)
        XCTAssertEqual(store.config.terms, ["x"])
        XCTAssertEqual(store.config.historyDays, 7)
        XCTAssertEqual(store.config.unloadAfterMinutes, 10)
        XCTAssertEqual(store.config.actions, Action.presets)
        XCTAssertEqual(store.config.dictationActionID, Action.presets.first?.id)
    }

    func testVocabularyMigrationMatchesOnlyTheInstalledEntryAndModel() throws {
        XCTAssertFalse(Config().usesVocabularyPack)
        var config = Config()
        let service = AIService(kind: .openAI)
        config.services = [service]
        config.terms = [VocabularyPack.legacyEntry, "My Word"]
        func oldFile(_ config: Config) throws -> Config {
            var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(config)) as! [String: Any]
            json.removeValue(forKey: "usesGPTVocabulary")
            return try JSONDecoder().decode(Config.self, from: JSONSerialization.data(withJSONObject: json))
        }
        XCTAssertEqual(try oldFile(config).terms, config.terms)
        config.speech = .cloud(ModelChoice(serviceID: service.id, model: "gpt-transcribe"))
        var migrated = try oldFile(config)
        XCTAssertTrue(migrated.usesVocabularyPack)
        XCTAssertEqual(migrated.terms, ["My Word"])
        let saved = try JSONEncoder().encode(migrated)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: saved) as? [String: Any])
        XCTAssertEqual(fields["usesGPTVocabulary"] as? Bool, true)
        XCTAssertNil(fields["usesVocabularyPack"])
        migrated.usesVocabularyPack = false
        let copy = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(migrated))
        XCTAssertFalse(copy.usesVocabularyPack)
        XCTAssertEqual(copy.terms, ["My Word"])
        XCTAssertEqual(SpeechVocabulary.prepare(copy), .prompt("My Word"))
        let disabled = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
        XCTAssertFalse(disabled.usesVocabularyPack)
        XCTAssertEqual(disabled.terms, config.terms)
        config.terms[0] += " edited"
        XCTAssertFalse(try oldFile(config).usesVocabularyPack)
        XCTAssertEqual(try oldFile(config).terms, config.terms)
    }

    func testPreparedVocabularyTracksDictionaryModelAndServiceChanges() throws {
        let directory = try makeTemporaryDirectory()
        let store = Store(directory: directory)
        let service = AIService(kind: .openAI)
        let native = SpeechChoice.cloud(ModelChoice(serviceID: service.id, model: "gpt-transcribe"))
        store.config.services = [service]
        store.config.speech = native
        XCTAssertEqual(store.speechVocabulary, .none)
        store.config.usesVocabularyPack = true
        XCTAssertEqual(store.speechVocabulary, .keywords(VocabularyPack.development.words))
        store.config.addTerms("My Word\ngithub")
        let words = ["My Word", "github"] + VocabularyPack.development.words.filter { $0 != "GitHub" }
        XCTAssertEqual(store.speechVocabulary, .keywords(words))
        XCTAssertEqual(Store(directory: directory).speechVocabulary, .keywords(words))
        let prompt = SpeechVocabulary.prompt(words.joined(separator: ", "))
        store.config.speech = .cloud(ModelChoice(serviceID: service.id, model: "whisper-1"))
        XCTAssertEqual(store.speechVocabulary, prompt)
        store.config.speech = native
        XCTAssertEqual(store.speechVocabulary, .keywords(words))
        store.config.services[0].baseURL += "/proxy"
        XCTAssertEqual(store.speechVocabulary, prompt)
        store.config.services[0].enabled = false
        XCTAssertEqual(store.speechVocabulary, .none)
        store.config.services = [service]
        XCTAssertEqual(store.speechVocabulary, .keywords(words))
        store.config.usesVocabularyPack = false
        XCTAssertEqual(store.speechVocabulary, .prompt("My Word, github"))
        store.config.services.removeAll()
        XCTAssertEqual(store.speechVocabulary, .none)
    }

    func testSwitchFromGPTToQwenAndBackRestoresTheExactNativeHints() throws {
        let store = Store(directory: try makeTemporaryDirectory())
        let service = AIService(kind: .openAI)
        let gpt = SpeechChoice.cloud(ModelChoice(serviceID: service.id, model: "gpt-transcribe"))
        store.config.services = [service]
        store.config.speech = gpt
        store.config.usesVocabularyPack = true
        let original = store.speechVocabulary
        XCTAssertEqual(original, .keywords(["TypeWhisper Lite", "Typeless", "Whisper", "Supabase",
                                            "GitHub", "Figma", "Codex", "Claude Code", "SwiftUI"]))
        store.config.speech = .qwen(folder: "Qwen3-ASR-1.7B-8bit")
        XCTAssertEqual(store.speechVocabulary, .qwen("术语：Typeless、Supabase、Figma、SwiftUI、Whisper、TypeWhisper Lite"))
        store.config.speech = gpt
        XCTAssertEqual(store.speechVocabulary, original)
        XCTAssertTrue(store.config.terms.isEmpty)
    }

    func testLocalEnginesNeverPrepareCloudHintsOrEnableAnAIAction() throws {
        let directory = try makeTemporaryDirectory()
        let store = Store(directory: directory)
        let recognizer = Recognizer(store: store, library: ModelLibrary(directory: directory))
        store.config.usesVocabularyPack = true
        store.config.terms = ["My Word"]
        store.config.corrections = [Correction(wrong: "NotShared", right: "Private")]
        XCTAssertEqual(store.speechVocabulary, .none)
        store.config.speech = .qwen(folder: "local")
        let pack = VocabularyPack.development
        XCTAssertEqual(pack.localWords, ["Typeless", "Supabase", "Figma", "SwiftUI", "Whisper", "TypeWhisper Lite"])
        XCTAssertTrue(Set(pack.localWords).isSubset(of: pack.words))
        let words = ["My Word"] + pack.localWords
        XCTAssertEqual(store.speechVocabulary, .qwen("术语：" + words.joined(separator: "、")))
        XCTAssertNil(recognizer.cloudHost)
        XCTAssertNil(store.config.dictationAction)
        store.config.speech = .apple
        XCTAssertEqual(store.speechVocabulary, .none)
        XCTAssertNil(recognizer.cloudHost)
        XCTAssertNil(store.config.dictationAction)
        store.config.speech = .qwen(folder: "other")
        store.config.usesVocabularyPack = false
        XCTAssertEqual(store.speechVocabulary, .none)
        XCTAssertEqual(store.config.terms, ["My Word"])
    }

    func testUnreadableFileIsKeptUnderAnotherName() throws {
        let directory = try makeTemporaryDirectory()
        try write("not json", in: directory)
        let store = Store(directory: directory)
        XCTAssertNotNil(store.loadProblem)
        let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        let backup = try XCTUnwrap(names.first { $0.hasPrefix("config.unreadable-") })
        XCTAssertEqual(try String(contentsOf: directory.appendingPathComponent(backup), encoding: .utf8), "not json")
    }

    func testDictationCleanupIsOffByDefault() {
        XCTAssertFalse(Config().cleansDictation)
        XCTAssertNil(Config().dictationAction)
    }

    func testActionWithoutModelUsesTheDefaultModel() {
        var config = Config()
        let service = AIService(kind: .openAI)
        config.services = [service]
        config.defaultModel = ModelChoice(serviceID: service.id, model: "m1")
        let used = config.model(for: Action(name: "t", icon: "star", prompt: "p"))
        XCTAssertEqual(used?.service, service)
        XCTAssertEqual(used?.model, "m1")
    }

    func testDisabledServiceGivesNoModel() {
        var config = Config()
        var service = AIService(kind: .openAI)
        service.enabled = false
        config.services = [service]
        config.defaultModel = ModelChoice(serviceID: service.id, model: "m1")
        XCTAssertNil(config.model(for: Action(name: "t", icon: "star", prompt: "p")))
    }
}

final class DamagedConfigTests: XCTestCase {
    @MainActor
    func testOneDamagedActionOnlyLosesItself() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let json = """
        {"terms":["Supabase"],"historyDays":"seven","actions":[
          {"id":"7E57A000-0000-4000-8000-000000000001","name":"好的","prompt":"p"},
          {"id":"broken"}]}
        """
        try Data(json.utf8).write(to: folder.appendingPathComponent("config.json"))
        let store = Store(directory: folder)
        XCTAssertEqual(store.config.actions.map(\.name), ["好的"])
        XCTAssertEqual(store.config.terms, ["Supabase"])
        XCTAssertEqual(store.config.historyDays, 30)
        XCTAssertNotNil(store.loadProblem)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        XCTAssertTrue(files.contains { $0.hasPrefix("config.unreadable") })
    }

    func testActionWithAnUnreadableModelIsNotSentToTheDefaultModel() {
        let json = #"{"id":"7E57A000-0000-4000-8000-000000000001","name":"a","prompt":"p","model":{"serviceID":"x"}}"#
        XCTAssertThrowsError(try JSONDecoder().decode(Action.self, from: Data(json.utf8)))
    }
}
