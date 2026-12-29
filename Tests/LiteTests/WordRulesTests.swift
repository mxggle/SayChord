import XCTest
@testable import Lite

final class WordRulesTests: XCTestCase {
    private func apply(_ wrong: String, _ right: String, to text: String) -> String {
        WordRules.apply([Correction(wrong: wrong, right: right)], to: text)
    }

    func testReplacementIgnoresCase() {
        XCTAssertEqual(apply("Superbase", "Supabase", to: "superbase and SUPERBASE"), "Supabase and Supabase")
    }

    func testLatinWordIsNotReplacedInsideALongerWord() {
        XCTAssertEqual(apply("API", "接口", to: "APIs and API"), "APIs and 接口")
    }

    func testChineseRuleReplacesAWholeWord() {
        XCTAssertEqual(apply("在次", "再次", to: "我在次确认"), "我再次确认")
    }

    func testChineseRuleDoesNotCutAcrossWords() {
        XCTAssertEqual(apply("在次", "再次", to: "存在次要问题"), "存在次要问题")
    }

    func testLatinWordNextToChineseIsReplaced() {
        XCTAssertEqual(apply("Superbase", "Supabase", to: "用Superbase做"), "用Supabase做")
    }

    func testEmptyRuleIsIgnored() {
        XCTAssertEqual(apply("  ", "x", to: "a b"), "a b")
    }
}
