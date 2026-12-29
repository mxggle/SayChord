import XCTest
@testable import Lite

final class CorrectionDraftTests: XCTestCase {
    private let text = "先用Superbase，再试 SUPERBASE 和 Superbases。"
    private let draft = CorrectionDraft(wrong: " Superbase ", right: " Supabase ", includeTerm: false)

    func testPreviewUsesTheSameBoundariesAsDictationAndKeepsRulesLocal() {
        var config = Config()
        XCTAssertEqual(draft.preview(in: text), "先用Supabase，再试 Supabase 和 Superbases。")
        draft.save(in: text, to: &config)
        XCTAssertEqual(config.corrections.count, 1)
        XCTAssertEqual(WordRules.apply(config.corrections, to: text), draft.preview(in: text))
        XCTAssertTrue(config.terms.isEmpty)
        XCTAssertFalse(config.cleansDictation)
    }

    func testExplicitHintDeduplicatesAndCaseOnlyCorrectionIsAllowed() {
        var config = Config()
        let casing = CorrectionDraft(wrong: "github", right: "GitHub", includeTerm: true)
        casing.save(in: "githubの設定", to: &config)
        XCTAssertEqual(config.terms, ["GitHub"])
        config.addTerms("GitHub\n  TypeWhisper Lite \r\n \nSupabase\nGitHub")
        XCTAssertEqual(config.terms, ["GitHub", "TypeWhisper Lite", "Supabase"])
        XCTAssertEqual(config.newTerms("   \n GitHub \r\n"), [])
    }

    func testSpacedVariantRequiresOptInAndPersistsAsAnEditableRule() throws {
        let text = "TypePlus と Type Plus と Type Pluses"
        var draft = CorrectionDraft(wrong: "TypePlus", right: "Typeless", includeTerm: false)
        XCTAssertEqual(draft.variant, "Type Plus")
        XCTAssertEqual(draft.preview(in: text), "Typeless と Type Plus と Type Pluses")
        draft.includeVariant = true
        var config = Config()
        draft.save(in: text, to: &config)
        let saved = try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config))
        XCTAssertEqual(saved.corrections.map(\.wrong), ["TypePlus", "Type Plus"])
        XCTAssertEqual(WordRules.apply(saved.corrections, to: text), "Typeless と Typeless と Type Pluses")
        XCTAssertTrue(saved.terms.isEmpty)
        draft.wrong = "Type Plus"
        XCTAssertEqual(draft.variant, "TypePlus")
        draft.right = "TypePlus Pro"
        XCTAssertNil(draft.variant)
        draft.wrong = "type less"
        XCTAssertNil(draft.variant)
    }

    func testVariantConflictDoesNotPartiallySave() {
        var config = Config()
        config.corrections = [Correction(wrong: "type plus", right: "Something Else")]
        let draft = CorrectionDraft(wrong: "TypePlus", right: "Typeless", includeTerm: true, includeVariant: true)
        XCTAssertNotNil(draft.problem(in: "TypePlus", config: config))
        draft.save(in: "TypePlus", to: &config)
        XCTAssertEqual(config.corrections.count, 1)
        XCTAssertTrue(config.terms.isEmpty)
    }

    func testDictionaryAvoidsCompetingSpellings() {
        var config = Config()
        config.addTerms("GitHub\ngithub\nGitHub")
        XCTAssertEqual(config.terms, ["GitHub"])
        let other = CorrectionDraft(wrong: "get hub", right: "Github", includeTerm: true)
        XCTAssertNotNil(other.problem(in: "get hub", config: config))
        let local = CorrectionDraft(wrong: "get hub", right: "Github", includeTerm: false)
        XCTAssertNil(local.problem(in: nil, config: config))
    }

    func testInvalidOrConflictingRulesAreRejectedWithoutSendingHints() {
        var config = Config()
        draft.save(in: text, to: &config)
        for (wrong, right) in [("", "x"), ("先", " "), ("先", "先"), ("super", "x"),
                               ("不存在", "x"), ("SUPERBASE", "x"), ("先", "x\ny")] {
            let other = CorrectionDraft(wrong: wrong, right: right, includeTerm: true)
            XCTAssertNotNil(other.problem(in: text, config: config))
            other.save(in: text, to: &config)
        }
        XCTAssertEqual(config.corrections.count, 1)
        XCTAssertEqual(config.corrections.first?.right, "Supabase")
        XCTAssertTrue(config.terms.isEmpty)
    }
}
