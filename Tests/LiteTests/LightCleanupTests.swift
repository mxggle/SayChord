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
                     "This is very, very important.", "嗯，运行 --dry-run", "打开 https://example.org",
                     "明天下午麻烦你把会议室的投影仪提前打开。"] {
            XCTAssertFalse(QuickCleanup.needsRequest(text), text)
        }
        for text in ["我，我想试试。", "就是就是那个。", "它老师会把字写错。", "周三，不对，周四。", "えっと、来週です。",
                     "Please send the the link.", "算了明天再说", "这个页面加载有点慢，加载的时候也没有提示。",
                     "Please check the login page and the signup page, then send me a short note about what is broken and who should fix it, so that we can plan the release.", "Um, send it.", "I want to, I want to test it.",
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

    func testAllowsRemovingRepeatedAndWithdrawnContent() {
        check("不要，不要提交", "不要提交。", safe: true)
        check("我可能，我可能明天到", "我可能明天到。", safe: true)
        check("先不要上线，我的意思就是先不要上线", "先不要上线。", safe: true)
        check("报价是三千元，对，就是三千元", "报价是三千元。", safe: true)
        check("周三不要约，算了，还是周三吧", "还是周三吧。", safe: true)
        check("只发给小王，不对，发给所有人", "发给所有人。", safe: true)
        check("第一个问题是慢，第二个问题是有一个按钮点不动", "第一个问题是慢，第二个问题是有按钮点不动。", safe: true)
        check("是不是特别慢，只不过不影响使用", "是不是很慢，不影响使用。", safe: true)
        check("改成 30 元", "改成30元。", safe: true)
        check("先返回四零一，算了还是返回四零三吧", "还是返回403吧。", safe: true)
        check("我们周三发，不是周三，是周四发，可能只发预览", "我们周四发，可能只发预览。", safe: true)
        check("这个不是给老板的不是是给客户的", "这个是给客户的。", safe: true)
        check("不是，我说的是另一个", "不是，我说的是另一个。", safe: true)
        check("先不要告诉客户，因为没写完，反正就是不要跟他们说", "先不要告诉客户，因为没写完。", safe: true)
        check("明天九点开会，不对，十点", "明天十点开会。", safe: true)
        check("买 3 个苹果，不对，4 个", "买 4 个苹果。", safe: true)
        check("预算一万亿元", "预算1000000000000元。", safe: true)
        check("预算一亿两千万元", "预算120000000元。", safe: true)
        check("下午三点开会，预算一万两千元", "下午3点开会，预算12000元。", safe: true)
        check("打开 /tmp/a.txt，不对，打开 /tmp/b.txt", "打开 /tmp/b.txt", safe: true)
        check("We might, we might need 3 servers, no wait, 4 servers", "We might need 4 servers.", safe: true)
    }

    func testStillRejectsDroppingSeparateLimitsOrAddingText() {
        check("不要提交代码，也不要发布版本", "提交代码，也不要发布版本。", safe: false)
        check("不去北京，不来上海", "去北京，不来上海。", safe: false)
        check("返回四零一", "返回403。", safe: false)
        check("预算一万亿元", "预算10000元。", safe: false)
        check("一亿亿亿亿元", "一亿元", safe: false)
        check("买3个苹果和3个橙子", "买苹果和3个橙子。", safe: false)
        check("买3个苹果和3个橙子", "买3个橙子。", safe: false)
        check("不要提交代码，不要提交文档", "提交代码，不要提交文档。", safe: false)
        check("不要上线，时间改成3点，不对，4点。", "上线，时间改成4点。", safe: false)
        check("这个不是必须的", "这个是必须的。", safe: false)
        check("嗯，买3个苹果，这不是给老板的", "这不是给老板的。", safe: false)
        check("不要告诉客户，也不要删除备份", "不要告诉客户。", safe: false)
        check("可能下雨，也可能降温", "可能下雨。", safe: false)
        check("先发预览，不要提交代码", "先发预览。", safe: false)
        check("Run `git status`", "Run `gitstatus`", safe: false)
        check("预算一万两千元", "预算10200元。", safe: false)
        check("报价 30 元，不对，35 元", "报价 30 元。", safe: false)
        check("打开 /tmp/a.txt，再打开 /tmp/b.txt", "打开 /tmp/b.txt", safe: false)
        check("怎么修这个问题", "你可以先检查日志，然后重启服务，再确认配置是否正确，最后重新部署一次看看。", safe: false)
    }

    func testLongerDictationGetsMoreTimeWithinALimit() {
        XCTAssertEqual(QuickCleanup.budget(for: ""), .seconds(2))
        XCTAssertEqual(QuickCleanup.budget(for: String(repeating: "字", count: 100)), .seconds(3))
        XCTAssertEqual(QuickCleanup.budget(for: String(repeating: "字", count: 5000)), .seconds(6))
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
        for prompt in LightCleanup.previousPrompts {
            XCTAssertNotEqual(prompt, LightCleanup.prompt)
            saved.prompt = prompt
            XCTAssertTrue(try roundTrip(saved).isLightCleanup)
        }
        saved.prompt += " Use my own rules."
        XCTAssertEqual(try roundTrip(saved), saved)
        XCTAssertFalse(saved.isLightCleanup)
        XCTAssertFalse(Action.presets[2].isLightCleanup)
    }
}
