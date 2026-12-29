import Foundation

/// Local post-processing only. The model, dictionary prompts and Actions don't receive these pairs.
struct CorrectionMemory: Codable, Equatable {
    struct Entry: Codable, Equatable, Identifiable {
        let correction: Correction
        var count: Int
        var id: UUID { correction.id }
        var learned: Bool { count >= threshold }
    }

    static let threshold = 3
    var enabled = false
    private(set) var entries: [Entry] = []

    init(enabled: Bool = false) { self.enabled = enabled }

    mutating func forget(_ id: UUID) { entries.removeAll { $0.id == id } }

    private func conflicts(_ pair: Correction, with rules: [Correction]) -> Bool {
        // Both are ordinary words. Let context decide, even for pairs learned before this update.
        if (pair.wrong == "老师" && pair.right == "老是") || (pair.wrong == "老是" && pair.right == "老师") { return true }
        return rules.contains { rule in
            rule.wrong.caseInsensitiveCompare(pair.wrong) == .orderedSame ||
            rule.wrong.caseInsensitiveCompare(pair.right) == .orderedSame ||
            rule.right.caseInsensitiveCompare(pair.wrong) == .orderedSame
        }
    }

    /// The observer delivers at most one stable edit per verified dictation.
    mutating func record(_ edit: LearnedEdit, manual: [Correction]) {
        let pair = Correction(wrong: edit.wrong, right: edit.right)
        guard enabled, !conflicts(pair, with: manual),
              !conflicts(pair, with: entries.filter(\.learned).map(\.correction)) else { return }
        // A competing spelling must earn three confirmations of its own.
        var count = 1
        if let index = entries.firstIndex(where: { $0.correction.wrong.caseInsensitiveCompare(edit.wrong) == .orderedSame }) {
            let previous = entries.remove(at: index)
            if previous.correction.right == edit.right { count = previous.count + 1 }
        }
        // Bound the work per utterance. Only evict unfinished candidates.
        if entries.count >= 64 {
            guard let index = entries.lastIndex(where: { !$0.learned }) else { return }
            entries.remove(at: index)
        }
        entries.insert(Entry(correction: pair, count: count), at: 0)
    }

    func apply(to text: String, manual: [Correction]) -> String {
        guard enabled else { return text }
        let active = entries.compactMap { entry in
            entry.learned && !conflicts(entry.correction, with: manual) ? entry.correction : nil
        }
        guard !active.isEmpty, LearnedEdit.safe(text) else { return text }
        return WordRules.apply(active, to: text)
    }
}
