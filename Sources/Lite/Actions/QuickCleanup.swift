import Foundation

/// Only the stock automatic cleanup on the official Luna endpoint uses this policy.
/// Explicit Actions, customized prompts and other providers keep their existing behavior.
enum QuickCleanup {
    static func supports(_ action: Action, config: Config) -> Bool {
        guard action.isLightCleanup, let ai = config.model(for: action) else { return false }
        let url = ai.service.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let endpoint = ServiceKind.openAI.defaultBaseURL
        return ai.service.kind == .openAI && ai.model == "gpt-6-luna" && (url == endpoint || url == endpoint + "/")
    }

    // A single pass before any keychain lookup or network request. Avoid sending clean
    // short commands, deliberate emphasis and technical literals for a second pass.
    // Long speech always goes: a silent change of mind has no local cue. Speech recognition already
    // drops many fillers, so a shorter text without a cue would only wait for nothing.
    private static let cues = try! NSRegularExpression(
        pattern: [
            #"嗯+[，,、。\s]|呃+|额[，,。]|那个[，,]|就是[，,]|就是说|不对[，,]|不是[，,]|算了|哦不|我(?:的意思)?是说|说错了|口误"#,
            #"老师(?:会|把|出|卡|识别|死机|报错|不|在|是|要|给)"#,
            #"えー?と[、,\s]|えっと|あの[、,]|なんか|いや[、,]|違う|訂正|じゃなくて"#,
            #"\b(?:um+|uh+|erm|i mean|make that|you know|no,? wait|scratch that)\b"#,
            #"(?:^|[\s，,、。])(?!very\b|really\b)([\p{L}]{1,12})[，,、]\s*\1"#,
            #"\b(?!very\b|really\b)([a-z]{1,12})\s+\2\b"#,
            #"([\p{Han}\p{Hiragana}\p{Katakana}]{2,9})[、，,\s]*\3"#,
            #"\b([a-z]+(?: [a-z]+){1,4})[, ]+\4\b"#,
            #"(?:就是|那个|然后).{0,30}(?:就是|那个|然后).{0,30}(?:就是|那个|然后)"#,
        ].joined(separator: "|"), options: .caseInsensitive
    )

    static func needsRequest(_ text: String) -> Bool {
        guard !text.isEmpty, !text.contains("://"), !text.contains("`"), !text.contains("--"),
              !text.contains("<source>"), !text.contains("</source>") else { return false }
        let range = NSRange(text.startIndex..., in: text)
        if cues.firstMatch(in: text, range: range) != nil { return true }
        let length = words.numberOfMatches(in: text, range: range)
        return length >= 30 || (length >= 16 && echo.firstMatch(in: text, range: range) != nil)
    }

    /// The same two characters again a little later, as in "加载有点慢，加载的时候".
    private static let echo = try! NSRegularExpression(pattern: #"([\p{Han}\p{Katakana}]{2}).{1,20}\1"#)

    /// One Han or kana character, or one word in other scripts.
    private static let words = try! NSRegularExpression(
        pattern: #"[\p{Han}\p{Hiragana}\p{Katakana}]|[^\s\p{P}\p{Han}\p{Hiragana}\p{Katakana}]+"#
    )

    /// Longer text takes longer to write out, so it gets more time.
    static func budget(for text: String) -> Duration {
        .milliseconds(min(2000 + text.utf16.count * 10, 6000))
    }

    struct TimedOut: Error {}
    static let timeoutNote = "轻度整理超时，已保留原文"

    /// The fast tier costs twice as much per token, still a small fraction of a cent per dictation,
    /// and avoids most slow answers.
    /// URLSession's timeout is an inactivity limit. Race it against a wall-clock
    /// deadline so even a slow trickle of data cannot hold up insertion.
    static func complete(_ api: AIClient, text: String, terms: [String], budget: Duration? = nil) async throws -> String {
        let deadline = ContinuousClock.now.advanced(by: budget ?? Self.budget(for: text))
        return try await withThrowingTaskGroup(of: String.self) { group in
            group.addTask {
                try await api.complete(model: "gpt-6-luna", system: PromptBuilder.system(Action.presets[0], terms: terms),
                                       user: PromptBuilder.user(text), timeout: 8, fastCleanup: true, tier: "fast")
            }
            group.addTask {
                try await Task.sleep(until: deadline, tolerance: .milliseconds(4), clock: .continuous)
                throw TimedOut()
            }
            defer { group.cancelAll() }
            guard let result = try await group.next(), ContinuousClock.now < deadline else { throw TimedOut() }
            return result
        }
    }
}
