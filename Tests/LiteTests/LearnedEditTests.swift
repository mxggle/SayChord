import XCTest
@testable import Lite

final class LearnedEditTests: XCTestCase {
    func testWholeWordSpellingAndSpacingInMixedDictation() {
        for (original, edited, wrong, right) in [
            ("📱 请用 Superbase。", "📱 请用 Supabase。", "Superbase", "Supabase"),
            ("我用TypePlus听写。", "我用Typeless听写。", "TypePlus", "Typeless"),
            ("Use Type Plus here.", "Use Typeless here.", "Type Plus", "Typeless"),
            ("支持 Type Whisper Lite 吗？", "支持 TypeWhisper Lite 吗？", "Type Whisper", "TypeWhisper"),
            ("打开Github", "打开GitHub", "Github", "GitHub"),
            ("用Fima做", "用Figma做", "Fima", "Figma"),
            ("我在次确认", "我再次确认", "在次", "再次"),
            ("フィグマの画面", "Figmaの画面", "フィグマ", "Figma"),
        ] {
            XCTAssertEqual(LearnedEdit.detect(original: original, edited: edited), LearnedEdit(wrong: wrong, right: right), original)
        }
    }

    func testSkipsRewritesAmbiguityAndUnrelatedTyping() {
        for (original, edited) in [
            ("Hello", "Hello"), ("Hello", "Hello!"), ("用", "有"), ("我对他", "我对她"),
            ("明天开会", "后天开会"), ("周一开会", "周二开会"), ("Keep the file", "Keep the files"),
            ("Talk to Alex", "Talk to John"), ("Send it", "Do not send it"), ("Open Superbase", "Open"),
            ("Open Superbase", "Open Supabase."), ("Open Superbase", "Open Supabase and continue"),
            ("Superbase and Fima", "Supabase and Figma"), ("Superbase and Superbase", "Supabase and Superbase"),
            ("发给张三", ""), ("", "新增文字"), (String(repeating: "字", count: 1501) + "Fima", "Figma"),
        ] {
            XCTAssertNil(LearnedEdit.detect(original: original, edited: edited), original)
        }
    }

    func testSkipsPotentialSecretsURLsAndNumbers() {
        for base in ["我的密码是 ", "API key ", "https://", "token: ", "name@", "id_", "パスワード "] {
            XCTAssertNil(LearnedEdit.detect(original: base + "Superbase", edited: base + "Supabase"))
        }
        for (original, edited) in [
            ("Superbase.com", "Supabase.com"), ("12354Superbase", "12354Supabase"),
            ("Code 123456", "Code 654321"), ("demo@Superbase.io", "demo@Supabase.io"),
        ] {
            XCTAssertNil(LearnedEdit.detect(original: original, edited: edited))
        }
    }
}
