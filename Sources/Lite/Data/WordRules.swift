import Foundation

/// Fixed replacements after recognition ("Superbase" → "Supabase").
enum WordRules {
    static func apply(_ corrections: [Correction], to text: String) -> String {
        corrections.reduce(text) { result, rule in
            let wrong = rule.wrong.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !wrong.isEmpty else { return result }
            var output = "", rest = result.startIndex
            while let match = result.range(of: wrong, options: .caseInsensitive, range: rest..<result.endIndex) {
                output += result[rest..<match.lowerBound]
                output += isWholeWord(match, in: result) ? rule.right : String(result[match])
                rest = match.upperBound
            }
            return output + result[rest...]
        }
    }

    /// Latin words must stand alone ("API" not in "APIs"). Han and kana have no spaces, so there the
    /// system's word splitter decides ("在次" matches in "我在次确认", not in "存在次要问题").
    private static func isWholeWord(_ range: Range<String.Index>, in text: String) -> Bool {
        func isLatin(_ c: Character) -> Bool { (c.isLetter || c.isNumber) && !isCJK(c) }
        let first = text[range.lowerBound], last = text[text.index(before: range.upperBound)]
        if range.lowerBound > text.startIndex, isLatin(first), isLatin(text[text.index(before: range.lowerBound)]) { return false }
        if range.upperBound < text.endIndex, isLatin(last), isLatin(text[range.upperBound]) { return false }
        guard isCJK(first) || isCJK(last) else { return true }

        let from = text.index(range.lowerBound, offsetBy: -20, limitedBy: text.startIndex) ?? text.startIndex
        let to = text.index(range.upperBound, offsetBy: 20, limitedBy: text.endIndex) ?? text.endIndex
        var splitsWord = false
        text.enumerateSubstrings(in: from..<to, options: [.byWords, .substringNotRequired]) { _, word, _, stop in
            if (word.lowerBound < range.lowerBound && range.lowerBound < word.upperBound)
                || (word.lowerBound < range.upperBound && range.upperBound < word.upperBound) {
                splitsWord = true
                stop = true
            }
        }
        return !splitsWord
    }

    static func isCJK(_ c: Character) -> Bool {
        c.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x3400...0x9FFF).contains($0.value) || (0x20000...0x323AF).contains($0.value) }
    }
}
