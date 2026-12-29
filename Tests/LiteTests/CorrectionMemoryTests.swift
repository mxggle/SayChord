import XCTest
@testable import Lite

final class CorrectionMemoryTests: XCTestCase {
    private let edit = LearnedEdit(wrong: "Superbase", right: "Supabase")

    func testOnlyTheThirdMatchingDictationEnablesWholeWordCorrections() throws {
        var memory = CorrectionMemory()
        memory.record(edit, manual: [])
        XCTAssertTrue(memory.entries.isEmpty)
        memory.enabled = true
        for n in 1...3 {
            memory.record(edit, manual: [])
            XCTAssertEqual(memory.entries.count, 1)
            XCTAssertEqual(memory.entries.first?.count, n)
            XCTAssertEqual(memory.apply(to: "Superbase", manual: []), n < 3 ? "Superbase" : "Supabase")
        }
        XCTAssertEqual(memory.apply(to: "superbase, SuperbaseKit", manual: []), "Supabase, SuperbaseKit")
        XCTAssertEqual(memory.apply(to: "https://Superbase.com", manual: []), "https://Superbase.com")
        XCTAssertEqual(memory.apply(to: "密码 Superbase", manual: []), "密码 Superbase")
        memory.enabled = false
        XCTAssertEqual(memory.apply(to: "Superbase", manual: []), "Superbase")
        memory.record(LearnedEdit(wrong: "TypePlus", right: "Typeless"), manual: [])
        XCTAssertEqual(memory.entries.count, 1)
        memory.enabled = true
        XCTAssertEqual(memory.apply(to: "Superbase", manual: []), "Supabase")
        memory.forget(try XCTUnwrap(memory.entries.first?.id))
        XCTAssertEqual(memory.apply(to: "Superbase", manual: []), "Superbase")
    }

    func testAmbiguousChineseWordsDoNotBecomeGlobalReplacements() {
        var memory = CorrectionMemory(enabled: true)
        for _ in 0..<3 {
            memory.record(LearnedEdit(wrong: "老师", right: "老是"), manual: [])
            memory.record(LearnedEdit(wrong: "老是", right: "老师"), manual: [])
        }
        XCTAssertTrue(memory.entries.isEmpty)
        XCTAssertEqual(memory.apply(to: "老师老是迟到。", manual: []), "老师老是迟到。")
    }

    func testCompetingCorrectionsRestartAndManualRulesTakePrecedence() {
        var memory = CorrectionMemory(enabled: true)
        let manual = [Correction(wrong: "superbase", right: "Other")]
        memory.record(edit, manual: manual)
        XCTAssertTrue(memory.entries.isEmpty)
        memory.record(LearnedEdit(wrong: "Superbase", right: "Super Base"), manual: [])
        memory.record(edit, manual: [])
        memory.record(edit, manual: [])
        XCTAssertEqual(memory.entries.first?.count, 2)
        memory.record(edit, manual: [])
        for _ in 1...3 {
            memory.record(LearnedEdit(wrong: "Supabase", right: "Superbase"), manual: [])
            memory.record(LearnedEdit(wrong: "Superbase", right: "Super Base"), manual: [])
        }
        XCTAssertEqual(memory.entries.count, 1)
        XCTAssertEqual(memory.apply(to: "Superbase", manual: []), "Supabase")
        XCTAssertEqual(memory.apply(to: "Superbase", manual: manual), "Superbase")
    }

    func testCapacityKeepsConfirmedRulesAndRecentCandidates() {
        var memory = CorrectionMemory(enabled: true)
        for _ in 1...3 { memory.record(edit, manual: []) }
        for i in 0..<100 { memory.record(LearnedEdit(wrong: "wrong\(i)", right: "right\(i)"), manual: []) }
        XCTAssertEqual(memory.entries.count, 64)
        XCTAssertEqual(memory.entries.first?.correction.wrong, "wrong99")
        XCTAssertEqual(memory.apply(to: "Superbase", manual: []), "Supabase")
    }

    @MainActor
    func testVotesSurviveRelaunchWithoutChangingCloudHintsOrManualRules() throws {
        let path = try makeTemporaryDirectory()
        let store = Store(directory: path)
        let service = AIService(kind: .openAI)
        store.config.services = [service]
        store.config.speech = .cloud(ModelChoice(serviceID: service.id, model: "gpt-transcribe"))
        store.config.usesVocabularyPack = true
        store.config.terms = ["Personal"]
        store.config.corrections = [Correction(wrong: "Foo", right: "Bar")]
        let hints = store.speechVocabulary
        store.config.correctionMemory.enabled = true
        let change = LearnedEdit(wrong: "Projekt", right: "Project")
        for _ in 1...2 { store.config.correctionMemory.record(change, manual: []) }
        let restored = Store(directory: path)
        XCTAssertEqual(restored.config.correctionMemory.entries.first?.count, 2)
        restored.config.correctionMemory.record(change, manual: [])
        XCTAssertEqual(restored.config.correctionMemory.apply(to: "Projekt", manual: []), "Project")
        XCTAssertEqual(restored.speechVocabulary, hints)
        restored.config.speech = .qwen(folder: "local")
        XCTAssertFalse(String(describing: restored.speechVocabulary).contains("Project"))
        XCTAssertEqual(restored.config.correctionMemory.apply(to: "Projekt", manual: []), "Project")
        restored.config.correctionMemory = CorrectionMemory(enabled: true)
        let empty = Store(directory: path)
        XCTAssertTrue(empty.config.correctionMemory.entries.isEmpty)
        XCTAssertEqual(empty.config.terms, ["Personal"])
        XCTAssertEqual(empty.config.corrections, store.config.corrections)
    }

    func testOnlyTheInsertedUTF16RangeCanBeRead() throws {
        let prefix = "前🙂 ".utf16.count, length = "Superbase".utf16.count
        let tail = " 后文".utf16.count, end = prefix + length
        let span = try XCTUnwrap(DictationSpan(originalLength: length, caret: NSRange(location: end, length: 0), total: end + tail))
        let range = try XCTUnwrap(span.range(caret: NSRange(location: end - 1, length: 0), total: end + tail - 1))
        XCTAssertEqual(range.location, prefix)
        XCTAssertEqual(range.length, "Supabase".utf16.count)
        XCTAssertNil(span.range(caret: NSRange(location: 1, length: 0), total: end + tail))
        XCTAssertNil(span.range(caret: NSRange(location: end, length: 2), total: end + tail))
        XCTAssertNil(span.range(caret: NSRange(location: prefix, length: 0), total: prefix + tail))
        XCTAssertNil(span.range(caret: NSRange(location: end, length: 0), total: end + tail + 33))
        XCTAssertNil(DictationSpan(originalLength: length, caret: NSRange(location: 0, length: 0), total: end))
    }
}
