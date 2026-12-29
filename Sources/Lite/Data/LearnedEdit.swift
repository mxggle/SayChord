import Foundation

/// A single, repeatable spelling change within one confirmed dictation.
struct LearnedEdit: Equatable, Sendable {
    let wrong: String
    let right: String

    static func detect(original: String, edited: String) -> Self? {
        guard original != edited, original.utf16.count <= 1500, edited.utf16.count <= 1532,
              safe(original), safe(edited) else { return nil }

        // Compare whole words so "Superbase" → "Supabase" never produces "er" → "a".
        var before = words(original), after = words(edited)
        while let word = before.first, word == after.first { before = before.dropFirst(); after = after.dropFirst() }
        while let word = before.last, word == after.last { before = before.dropLast(); after = after.dropLast() }
        guard !before.isEmpty, !after.isEmpty else { return nil }
        let wrong = phrase(before, in: original), right = phrase(after, in: edited)
        guard plausible(wrong, right, tokens: (before.count, after.count), in: original) else { return nil }

        // The same rule must reproduce the complete edit, including untouched punctuation.
        // This also rejects changing just one of several occurrences of the same word.
        let correction = Correction(wrong: wrong, right: right)
        guard WordRules.apply([correction], to: original) == edited else { return nil }
        return Self(wrong: wrong, right: right)
    }

    static func safe(_ text: String) -> Bool {
        let sensitive = #"(?i)[@/\\_#=%&<>*]|[a-z0-9]\.[a-z0-9]|password|passcode|passphrase|apikey|secret|\b(?:token|pin|otp|key)\b|密码|密碼|密钥|密鑰|私钥|口令|验证码|驗證碼|パスワード|暗証|認証コード"#
        return text.range(of: sensitive, options: .regularExpression) == nil
    }

    private static func words(_ text: String) -> ArraySlice<Substring> {
        var result: [Substring] = []
        text.enumerateSubstrings(in: text.startIndex..<text.endIndex, options: [.byWords, .substringNotRequired]) { _, range, _, _ in
            // The Chinese segmenter sometimes emits the space next to a product name.
            if text[range].contains(where: { $0.isLetter || $0.isNumber }) { result.append(text[range]) }
        }
        return result[...]
    }

    private static func phrase(_ words: ArraySlice<Substring>, in text: String) -> String {
        String(text[words[words.startIndex].startIndex..<words[words.index(before: words.endIndex)].endIndex])
    }

    private static func plausible(_ wrong: String, _ right: String, tokens: (Int, Int), in original: String) -> Bool {
        func latin(_ word: String) -> Bool {
            let pieces = word.split(separator: " ")
            return (3...24).contains(word.count) && pieces.count <= 2 && pieces.joined(separator: " ") == word &&
                pieces.allSatisfy { $0.count >= 2 && $0.allSatisfy { $0.isASCII && $0.isLetter } }
        }
        func cjk(_ word: String) -> Bool {
            (2...8).contains(word.count) && word.allSatisfy { $0.isLetter && WordRules.isCJK($0) && !$0.isNumber }
        }
        let a = latin(wrong), b = latin(right)
        if a && b {
            // Allow joining or splitting a product name, not a two-word rewrite.
            guard min(tokens.0, tokens.1) == 1 else { return false }
            let x = wrong.lowercased().filter { $0 != " " }, y = right.lowercased().filter { $0 != " " }
            if x == y { return true }
            guard max(x.count, y.count) >= 5 || right.contains(where: \.isUppercase) else { return false }
            guard !x.hasPrefix(y), !y.hasPrefix(x), !x.hasSuffix(y), !y.hasSuffix(x) else { return false }
            return x.difference(from: y).count <= min(6, (max(x.count, y.count) + 1) / 2)
        }
        // Japanese names often arrive as kana instead of Latin letters.
        if a || b {
            let name = a ? right : wrong
            return cjk(name) && name.unicodeScalars.allSatisfy { (0x30A1...0x30FE).contains($0.value) }
        }
        guard cjk(wrong), cjk(right), min(tokens.0, tokens.1) == 1 else { return false }
        if original.unicodeScalars.contains(where: { (0x3040...0x30FF).contains($0.value) }) {
            return wrong.count == right.count && wrong.difference(from: right).count == 2
        }
        // Require Chinese homophones, rather than learning a change of meaning such as 明天 → 后天.
        func reading(_ word: String) -> String? {
            word.applyingTransform(.toLatin, reverse: false)?.folding(options: .diacriticInsensitive, locale: nil)
        }
        guard let first = reading(wrong) else { return false }
        return first == reading(right)
    }
}
