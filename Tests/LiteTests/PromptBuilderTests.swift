import XCTest
@testable import Lite

final class PromptBuilderTests: XCTestCase {
    private let action = Action(name: "t", icon: "star", prompt: "Clean it.")

    func testSourceTextIsOnlyInTheUserMessage() {
        let text = "unique-source-4711"
        XCTAssertFalse(PromptBuilder.system(action, terms: []).contains(text))
        XCTAssertEqual(PromptBuilder.user(text), "<source>\n\(text)\n</source>")
    }

    func testTermsAreListedInTheSystemMessage() {
        XCTAssertTrue(PromptBuilder.system(action, terms: ["Supabase", "MLX"]).contains("Supabase, MLX"))
    }

    func testCleanRemovesThinkingBlock() {
        XCTAssertEqual(PromptBuilder.clean("<think>hmm\nmore</think>\n\nAnswer"), "Answer")
    }

    func testCleanRemovesSourceTagsAndWhitespace() {
        XCTAssertEqual(PromptBuilder.clean("  \n<source>\nAnswer\n</source>\n  "), "Answer")
    }
}
