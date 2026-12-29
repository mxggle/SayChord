import XCTest
@testable import Lite

final class LightCleanupTests: XCTestCase {
    private func check(_ source: String, _ output: String, safe: Bool, line: UInt = #line) {
        let problem = LightCleanup.problem(source: source, result: output)
        XCTAssertEqual(problem == nil, safe, "\(source) → \(output) \(problem ?? "")", line: line)
    }

    func testOnlyOrdinaryLunaPresetUsesTheFastPath() {
        var config = Config()
        let service = AIService(kind: .openAI)
        config.services = [service]
        var cleanup = Action.presets[0]
        cleanup.model = ModelChoice(serviceID: service.id, model: "gpt-6-luna")
        XCTAssertTrue(QuickCleanup.supports(cleanup, config: config))
        cleanup.prompt += " Never change case."
        XCTAssertFalse(QuickCleanup.supports(cleanup, config: config))
        cleanup.prompt = LightCleanup.prompt
        config.services[0].baseURL = "https://example.org/v1"
        XCTAssertFalse(QuickCleanup.supports(cleanup, config: config))
        config.services = [service]
        cleanup.model?.model = "other"
        XCTAssertFalse(QuickCleanup.supports(cleanup, config: config))
    }

    func testRoutingSkipsClearSentencesAndDetectsStutters() {
        for text in ["好的。", "这个按钮就是用来暂停的。", "我的老师今天请假。", "我们这个产品", "明日は何時ですか？",
                     "This is very, very important.", "嗯，运行 --dry-run", "打开 https://example.org"] {
            XCTAssertFalse(QuickCleanup.needsRequest(text), text)
        }
        for text in ["我，我想试试。", "就是就是那个。", "它老师会把字写错。", "周三，不对，周四。", "えっと、来週です。",
                     "Please send the the link.", "Um, send it.", "I want to, I want to test it.",
                     "我准备打开打开设置。", "先说一下、说一下原因。", String(repeating: "长句子", count: 20)] {
            XCTAssertTrue(QuickCleanup.needsRequest(text), text)
        }
    }

    func testAllowsLightEditsAndExplicitCorrections() {
        check("改成 30 元，不对，改成 35 元，不要上线。", "改成 35 元，不要上线。", safe: true)
        check("改成 30 元，不对，改成 35 元，不要上线。", "改成 35 美元，不要上线。", safe: false)
        check("30 元还是 35 元？", "35 元", safe: false)
        check("嗯，周三，不对，周四，可能只发预览", "周四，可能只发预览。", safe: true)
        check("明天上午九点，不对，是下午三点半开会。", "明天下午三点半开会。", safe: true)
        check("3件不对改成4件", "4件", safe: true)
        check("3点，不对，4点，不对，3点。", "3点。", safe: true)
        check("えーと、3件、いや、2件だけ。", "2件だけ。", safe: true)
        check("At 3, sorry, at 4 in room 12.", "At 4 in room 12.", safe: true)
        check("Uh, open https://example.com/docs", "Open https://example.com/docs.", safe: true)
        check("先看 GitHub 上的 PR，再跑 swift test", "先看 GitHub 上的 PR，再跑 swift test。", safe: true)
    }

    func testRejectsChangingTheWrongNumberOrInventingOne() {
        check("周二 3点还是4点", "周二4点", safe: false)
        check("At 3, sorry, at 4 in room 12.", "At 3 in room 12.", safe: false)
        check("At 3, sorry, at 4 in room 12.", "At 4 in room 21.", safe: false)
        check("明天开会", "明天10点开会", safe: false)
        check("1.2% to 3%", "12% to 3%", safe: false)
        check("合計は三千円", "合計は三万円", safe: false)
        check("明天上午九点，不对，是下午三点半开会。", "明天上午三点半开会。", safe: false)
        check("10美元", "10欧元", safe: false)
        check("10 kg", "10 mg", safe: false)
        check("版本 0.2.1", "版本 0.2.2", safe: false)
    }

    func testKeepsNegationAndLimitsInAllThreeLanguages() {
        check("这次只做预览，不要提交。", "这次做预览，不要提交。", safe: false)
        check("暂不发布", "发布。", safe: false)
        check("可能要重试", "要重试", safe: false)
        check("2件だけお願いします", "2件お願いします。", safe: false)
        check("まだ送金しないでください。", "まだ送金してください。", safe: false)
        check("Maybe don't deploy.", "Maybe deploy.", safe: false)
        check("Ship it.", "Never ship it.", safe: false)
    }

    func testRejectsChangedTechnicalLiterals() {
        check("打开 https://example.org/ABC", "打开 https://example.org/abc", safe: false)
        check("用 --dry-run 运行", "运行", safe: false)
        check("Read /tmp/Foo.swift", "Read /tmp/foo.swift", safe: false)
        check("Read ../Foo.swift", "Read /Foo.swift", safe: false)
        check("Read src/Foo.swift", "Read test/Foo.swift", safe: false)
        check("Use user_id", "Use userId", safe: false)
        check("Run `git status`", "Run git pull", safe: false)
    }

    func testOnlyTheOriginalBuiltInPromptMigrates() throws {
        func roundTrip(_ action: Action) throws -> Action {
            try JSONDecoder().decode(Action.self, from: JSONEncoder().encode(action))
        }
        var saved = Action.presets[0]
        saved.name = "My preset"
        saved.output = .preview
        saved.model = ModelChoice(serviceID: UUID(), model: "private")
        saved.prompt = LightCleanup.originalPrompt
        let upgraded = try roundTrip(saved)
        XCTAssertTrue(upgraded.isLightCleanup)
        XCTAssertEqual(upgraded.name, saved.name)
        XCTAssertEqual(upgraded.model, saved.model)
        XCTAssertEqual(upgraded.output, .preview)
        var copied = saved
        copied.id = UUID()
        XCTAssertEqual(try roundTrip(copied), copied)
        saved.prompt += " Use my own rules."
        XCTAssertEqual(try roundTrip(saved), saved)
        XCTAssertFalse(saved.isLightCleanup)
        XCTAssertFalse(Action.presets[2].isLightCleanup)
    }
}
