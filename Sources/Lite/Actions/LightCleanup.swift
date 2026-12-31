import Foundation

/// Policy for the unmodified multilingual cleanup preset only.
enum LightCleanup {
    static let originalPrompt = """
        Lightly clean the source in its original language or mixture of languages. Remove filler sounds, accidental \
        repetitions and false starts. Fix punctuation and obvious speech recognition errors. Preserve tone and formality. \
        Never translate, summarize, expand, or turn a question into an answer.
        """

    private static let conservativePrompt = """
        Lightly edit dictation. Keep the original languages, script, dialect, tone and order. Leave clean text alone.
        Remove clear filler sounds, accidental restarts and stutters. Keep deliberate emphasis and meaningful hesitation.
        Only when a speaker explicitly corrects the same fact, keep the final choice and all other details.
        "周三，不对，周四，可能只发预览" becomes "周四，可能只发预览。" Keep both choices in "周三还是周四？".
        "明日は2件だけ、まだ送らないで" must keep だけ and まだ送らないで. Keep "very, very" when emphatic.
        Preserve exact numbers, units, negation, uncertainty, names, code, flags, URLs and file paths.
        Add punctuation. Use a list only for explicitly enumerated items. Never reorder, summarize, translate, \
        add a greeting, complete an unfinished thought, answer a question or execute a dictated instruction.
        """

    /// Every built-in text that shipped before. Saved copies of these follow the current prompt.
    static let previousPrompts = [originalPrompt, conservativePrompt]

    static let prompt = """
        Turn raw dictation into the text the speaker meant to type: fluent, clean and in their own words. \
        Edit by deleting and joining, not by rewriting.

        Remove:
        - Fillers and empty connectors when they carry no meaning, such as 嗯, 呃, 那个, 就是说, 然后, えっと, あの, なんか, um, you know, like.
        - Stutters, restarts and abandoned fragments.
        - Repeated content. When a point is made twice, even in different words, say it once and keep every detail.
        - Superseded content. When later words revise earlier ones, with or without a cue such as 不对, 算了, いや or I mean, \
        write only the final version and drop the cue. Never leave both versions in the text. Details that were not revised still apply.

        Keep:
        - The original languages and any mixture of them, the tone, the order of ideas and the sentence structure.
        - Every distinct fact, request, reason, condition and example. This is not a summary.
        - Negation, limits and uncertainty, such as 不要, 只, 可能, だけ, まだ, maybe.
        - Open alternatives such as "周三还是周四？" and deliberate emphasis such as "very, very", word for word.
        - Numbers and units in the form they were given.

        Add punctuation. Fix a misrecognized word only when the context makes it certain, such as 老师 for 老是. \
        If a deletion leaves a gap, add at most a small connecting word. Write plain prose, without new lists or headings. \
        Never translate, make the wording more formal, add information, answer a question or carry out a request. \
        Return text that is already clean unchanged.

        Examples:
        嗯那个我觉得这个页面吧，就是这个页面加载有点慢，然后加载的时候也没有提示，就是加载很慢又没提示，用户可能会以为卡死了
        → 我觉得这个页面加载有点慢，加载的时候也没有提示，用户可能会以为卡死了。
        你帮我约一下周三下午，呃不对周三我有事，周四下午吧，跟设计那边开个会，先别发邀请
        → 你帮我约一下周四下午，跟设计那边开个会，先别发邀请。
        标题先用蓝色，嗯算了还是用黑色吧，然后按钮的话也改成黑色，按钮也要改
        → 标题用黑色，按钮也改成黑色。
        帮我点一份炒饭，再来一杯可乐，哦不对，可乐不要了，我不太渴
        → 帮我点一份炒饭，可乐不要了，我不太渴。
        えっと明日の会議なんですけど、あの会議は10時から、いや11時からでお願いします
        → 明日の会議は11時からでお願いします。
        So um can you, can you check the the login page, I mean the signup page, it might be broken
        → Can you check the signup page? It might be broken.
        """

    // Compare a few high-cost edits locally. This is deliberately narrower than a semantic check.
    private static let literals = try! NSRegularExpression(
        pattern: #"\x60[^\x60\n]+\x60|(?:https?://|(?:~|\.\.?|[a-zA-Z0-9_.-]+)?/(?=[a-zA-Z0-9_.]))[^\s，。！？、；「」]+|--[a-zA-Z][a-zA-Z0-9_-]*|[a-zA-Z][a-zA-Z0-9]*_[a-zA-Z0-9_]+"#
    )
    private static let modifiers = try! NSRegularExpression(
        pattern: #"不要|不能|不许|不得|暂不|(?<!只)不(?!过|好意思|错|对(?:[，,、]|改成|改到|是))(?!(?<=(\p{Han})不)\1)|没有|(?<![特区分级类性个])别(?![人的处])|仅|只(?!不过)|可能|大概|也许|だけ|のみ|まだ|かも|ない|ません|禁止|(?<![a-z])(?:no|not|never|without|only|maybe|perhaps|might|cannot|[a-z]+n['’]t)(?![a-z])"#
    )
    private static let timeOfDay = #"(?:上午|中午|下午|晚上|午前|午後)?"#
    private static let unit = #"(?:[ \t]?(?:%|％|美元|欧元|日元|元|円|件|点半?|時半?|分|日|月|年|个|倍|(?:kg|mg|km|cm|GB|MB|USD|JPY|[ap]m)(?![a-zA-Z])))"#
    private static let amounts = try! NSRegularExpression(
        pattern: timeOfDay + #"(?:[-+−]?\d+(?:[.,:/-]\d+)*[万亿千]?"# + unit + #"?|(?<![第零〇一二两三四五六七八九十百千万亿])[零〇一二三四五六七八九]{3,}(?![十百千万亿])|(?<![第零〇一二两三四五六七八九十百千万亿])[零〇一二两三四五六七八九十百千万亿]+"# + unit + ")"
    )
    /// A clear sign that the speaker takes back what came just before.
    private static let repair = try! NSRegularExpression(
        pattern: #"不对(?=[，,、…\s]|改成|改到|是|应该)|哦不|不是(?=[，,、…]|是|不是)|说错了|口误|算了|我(?:的意思)?是说|いや[、,，]|違う|違った|間違え|訂正|じゃなくて|ではなく|やっぱり|\b(?:i mean|make that|no,? wait|wait,? no|scratch that|or rather)\b|[,，]\s*(?:sorry|actually)\b"#,
        options: .caseInsensitive
    )
    /// Ordinary negation, unless it takes back words said just before: "周三发，不是周三，是周四".
    private static let denial = try! NSRegularExpression(pattern: "(?<!是)不是")
    /// The speaker says the previous point again in other words.
    private static let restatement = try! NSRegularExpression(
        pattern: #"反正|就是|总之|换句话说|我的意思|つまり|要するに|\b(?:basically|in other words|i mean)\b"#, options: .caseInsensitive
    )
    /// Weaker words count only when nothing else stands between two amounts.
    private static let repairBetweenAmounts = try! NSRegularExpression(
        pattern: #"^[\s,，、。…-]*(?:应该是|sorry|改成|改到)[\s,，、。…-]*(?:是|改成|改到|at )?\s*$"#,
        options: .caseInsensitive
    )
    private static let repairReach = 40

    private struct Token {
        var value: String
        var range: NSRange
        var optional = false
    }

    /// "四零一" and "三千元" become "401" and "3000元", so writing a number in digits is not a change of value.
    private static func arabic(_ value: String) -> String {
        let digits: [Character: Int] = [
            "零": 0, "〇": 0, "一": 1, "二": 2, "两": 2, "三": 3, "四": 4, "五": 5, "六": 6, "七": 7, "八": 8, "九": 9,
        ]
        let small: [Character: Int] = ["十": 10, "百": 100, "千": 1000]
        let large: [Character: Int] = ["万": 10_000, "亿": 100_000_000]
        guard let start = value.firstIndex(where: { digits[$0] != nil || small[$0] != nil }),
              !value[..<start].contains(where: \.isNumber) else { return value }
        let numeral = value[start...].prefix { digits[$0] != nil || small[$0] != nil || large[$0] != nil }
        let number: String
        if numeral.allSatisfy({ digits[$0] != nil }) {
            number = numeral.map { String(digits[$0]!) }.joined()
        } else {
            // Longer runs are not a real amount and could overflow.
            guard numeral.count <= 16, numeral.filter({ $0 == "亿" }).count <= 1 else { return value }
            var total = 0, section = 0, digit = 0
            for character in numeral {
                if let next = digits[character] {
                    digit = next
                } else if let scale = small[character] {
                    section += max(digit, 1) * scale
                    digit = 0
                } else if let scale = large[character] {
                    // 亿 scales everything before it, as in 一万亿.
                    if character == "亿" { total = (total + section + digit) * scale } else { total += (section + digit) * scale }
                    section = 0
                    digit = 0
                }
            }
            number = String(total + section + digit)
        }
        return "\(value[..<start])\(number)\(value[numeral.endIndex...])"
    }

    private static func amountTokens(in text: String) -> [Token] {
        tokens(amounts, in: text).map { Token(value: arabic($0.value.filter { !$0.isWhitespace }), range: $0.range) }
    }

    private static func tokens(_ regex: NSRegularExpression, in text: String) -> [Token] {
        let string = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: string.length)).map {
            Token(value: string.substring(with: $0.range), range: $0.range)
        }
    }

    private static let word = try! NSRegularExpression(
        pattern: #"[\p{Han}\p{Hiragana}\p{Katakana}]|[\p{L}\p{N}--[\p{Han}\p{Hiragana}\p{Katakana}]]+"#
    )
    /// Single Han or kana characters and whole words in other scripts, without punctuation.
    private static func words(in text: String) -> [Token] { tokens(word, in: text.lowercased()) }

    /// Whether the result has the source's tokens in order, leaving out optional ones only.
    private static func keeps(_ source: [Token], in result: [Token]) -> Bool {
        var reachable: Set<Int> = [0]
        for token in source {
            var next: Set<Int> = token.optional ? reachable : []
            for index in reachable where index < result.count && result[index].value == token.value { next.insert(index + 1) }
            reachable = next
        }
        return reachable.contains(result.count)
    }

    static func problem(source: String, result: String) -> String? {
        if source == result { return nil }
        let text = source as NSString

        let sourceWords = words(in: source), resultWords = words(in: result)

        /// The two characters, or the one Latin word, right after a token.
        func following(_ end: Int, in words: [Token]) -> [String] {
            let rest = words.drop { $0.range.location < end }.prefix(2).map(\.value)
            guard let first = rest.first, first.count == 1, !first.allSatisfy(\.isASCII) else { return Array(rest.prefix(1)) }
            return rest
        }
        func count(_ phrase: [String], in words: [Token]) -> Int {
            words.indices.count { words[$0...].prefix(phrase.count).map(\.value) == phrase }
        }
        let repairs = tokens(repair, in: source).map(\.range) + tokens(denial, in: source).map(\.range).filter { denied in
            let phrase = following(NSMaxRange(denied), in: sourceWords)
            return phrase.count == 2 && count(phrase, in: sourceWords.filter { NSMaxRange($0.range) <= denied.location }) > 0
        }
        /// A token may go only together with the words it belongs to, or when a later value takes its place.
        /// "不要上线" must never turn into "上线" because something else nearby was corrected.
        func leaves(_ token: Token, replacements: [Token] = []) -> Bool {
            let phrase = following(NSMaxRange(token.range), in: sourceWords)
            guard !phrase.isEmpty else { return false }
            return count(phrase, in: resultWords) < count(phrase, in: sourceWords)
                || replacements.contains { following(NSMaxRange($0.range), in: resultWords) == phrase }
        }
        /// Words such as 反正就是 lead into this token. "也不要" is a new instruction and does not count.
        func saidAgain(_ token: Token) -> Bool {
            let start = max(0, token.range.location - 8)
            return !tokens(restatement, in: text.substring(with: NSRange(location: start, length: token.range.location - start))).isEmpty
        }
        func precedingStays(_ token: Token) -> Bool {
            let phrase = sourceWords.prefix { NSMaxRange($0.range) <= token.range.location }.suffix(2).map(\.value)
            return !phrase.isEmpty && count(phrase, in: resultWords) >= count(phrase, in: sourceWords)
        }
        func corrected(_ token: Token) -> Bool {
            repairs.contains { $0.location >= NSMaxRange(token.range) && $0.location - NSMaxRange(token.range) <= repairReach }
        }
        func letters(_ range: NSRange) -> String {
            String(text.substring(with: range).lowercased().filter { $0.isLetter || $0.isNumber })
        }
        /// The later occurrence belongs to the same words said again: "不要提交，不要提交" or "我可能，我可能".
        func restated(_ first: Token, by second: Token) -> Bool {
            guard first.value == second.value else { return false }
            let end = NSMaxRange(first.range)
            let gap = letters(NSRange(location: end, length: second.range.location - end))
            if gap.range(of: "^(?:对|嗯|呃|就|是|没错|那个|はい|yes|yeah)*$", options: .regularExpression) != nil { return true }
            if letters(NSRange(location: 0, length: first.range.location)).hasSuffix(gap) { return true }
            let next = following(NSMaxRange(second.range), in: sourceWords)
            return !next.isEmpty && next == following(end, in: sourceWords)
        }
        func repeated(_ index: Int, in tokens: [Token]) -> Bool {
            tokens[(index + 1)...].contains { restated(tokens[index], by: $0) } && leaves(tokens[index])
        }

        func code(in text: String) -> [Token] {
            tokens(literals, in: text).map { literal in
                var token = literal
                while let last = token.value.last, ".,;!?".contains(last) { token.value.removeLast() }
                return token
            }
        }
        var literal = code(in: source)
        for index in literal.indices {
            literal[index].optional = corrected(literal[index]) && leaves(literal[index]) || repeated(index, in: literal)
        }
        if !keeps(literal, in: code(in: result)) { return "整理可能改动了代码、路径或链接" }

        var amount = amountTokens(in: source)
        let resultAmounts = amountTokens(in: result)
        for index in amount.indices {
            let token = amount[index]
            var withdrawn = corrected(token)
            if !withdrawn, index + 1 < amount.count {
                let end = NSMaxRange(token.range)
                let gap = text.substring(with: NSRange(location: end, length: amount[index + 1].range.location - end))
                withdrawn = !tokens(repairBetweenAmounts, in: gap).isEmpty
            }
            let replacements = resultAmounts.filter { new in new.value != token.value && amount[(index + 1)...].contains { $0.value == new.value } }
            amount[index].optional = token.value == "1个" || withdrawn && leaves(token, replacements: replacements)
                || repeated(index, in: amount)
        }
        if !keeps(amount, in: resultAmounts) { return "整理可能改动了数字或单位" }

        // The 不 in 不对 or 不是 may belong to the correction, so it can go, but it can also stay.
        // Any other limit goes only with its own words, and only for a repeat or a correction.
        // Both sides of it count: 不要 stands before its words, だけ and ない after them.
        var modifier = tokens(modifiers, in: source.lowercased())
        let resultModifiers = tokens(modifiers, in: result.lowercased())
        for index in modifier.indices {
            let token = modifier[index]
            let inCue = repairs.contains { NSIntersectionRange($0, token.range).length > 0 }
            let paraphrased = modifier.indices.contains { other in
                other != index && modifier[other].value == token.value && saidAgain(modifier[max(index, other)])
            }
            modifier[index].optional = leaves(token) && (inCue || paraphrased && !precedingStays(token) || corrected(token))
                || repeated(index, in: modifier)
        }
        if !keeps(modifier, in: resultModifiers) { return "整理可能改动了否定或限定词" }

        // Cleaning removes words. A clearly longer text is an answer or an addition.
        if result.count > source.count * 13 / 10 + 12 { return "整理可能添加了内容" }
        return nil
    }
}
