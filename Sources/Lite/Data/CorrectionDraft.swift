import Foundation

/// A correction is private by default. Only explicit dictionary entries become model hints.
struct CorrectionDraft {
    var wrong: String
    var right: String
    var includeTerm: Bool
    var includeVariant = false

    private var rule: Correction {
        Correction(wrong: wrong.trimmingCharacters(in: .whitespacesAndNewlines),
                   right: right.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Some engines alternate between "TypePlus" and "Type Plus". Offer the other
    /// spelling explicitly. Never make all existing rules fuzzy or strip arbitrary spaces.
    var variant: String? {
        let key = rule.wrong
        let other: String
        if key.range(of: #"^[A-Za-z]+$"#, options: .regularExpression) != nil {
            other = key.replacingOccurrences(of: #"(?<=[a-z])(?=[A-Z])"#, with: " ", options: .regularExpression)
        } else if key.range(of: #"^[A-Za-z]+(?: [A-Z][a-z]+)+$"#, options: .regularExpression) != nil {
            other = key.replacingOccurrences(of: " ", with: "")
        } else { return nil }
        // The second rule must never rewrite the output of the first one.
        return other == key || rule.right.range(of: other, options: .caseInsensitive) != nil ? nil : other
    }

    private var rules: [Correction] {
        let main = rule
        guard includeVariant, let variant else { return [main] }
        return [main, Correction(wrong: variant, right: main.right)]
    }

    func preview(in text: String) -> String {
        guard !rule.right.isEmpty else { return text }
        return WordRules.apply(rules, to: text)
    }

    func problem(in text: String?, config: Config) -> String? {
        let rule = rule
        guard !rule.wrong.isEmpty else { return "请从原文中选择需要纠正的词" }
        guard !rule.right.isEmpty else { return "请输入正确写法" }
        guard rule.wrong != rule.right else { return "两种写法相同" }
        guard !rule.wrong.contains(where: \.isNewline), !rule.right.contains(where: \.isNewline) else {
            return "请一次只纠正一个词或短语"
        }
        for candidate in rules {
            if let existing = config.corrections.first(where: {
                $0.wrong.trimmingCharacters(in: .whitespacesAndNewlines).caseInsensitiveCompare(candidate.wrong) == .orderedSame
            }) {
                return "已有规则「\(existing.wrong) → \(existing.right)」，可在词典中删除"
            }
        }
        if includeTerm, let other = config.terms.first(where: { $0 != rule.right && $0.caseInsensitiveCompare(rule.right) == .orderedSame }) {
            return "词典已有「\(other)」，请先删除该项或取消勾选"
        }
        if let text, preview(in: text) == text { return "未匹配到完整的错词，请检查选词范围" }
        return nil
    }

    func save(in text: String?, to config: inout Config) {
        guard problem(in: text, config: config) == nil else { return }
        config.corrections.append(contentsOf: rules)
        if includeTerm { config.addTerms(rule.right) }
    }
}

extension Config {
    /// Keep the original order and spelling. A multi-word product name is one hint.
    func newTerms(_ lines: String) -> [String] {
        var seen = Set(terms.map { $0.lowercased() })
        return lines.split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    mutating func addTerms(_ lines: String) {
        terms.append(contentsOf: newTerms(lines))
    }
}
