import AppKit
import Carbon.HIToolbox

/// A short-lived reader for one verified insertion. No keyboard event tap or clipboard access.
@MainActor
final class CorrectionLearner {
    private var task: Task<Void, Never>?

    deinit { task?.cancel() }

    func stop() {
        task?.cancel()
        task = nil
    }

    func watch(_ text: String, in element: AXUIElement, start: Int, store: Store) {
        stop()
        guard store.config.correctionMemory.enabled, (2...1500).contains(text.utf16.count) else { return }
        let field = DictationField(element: element, start: start)
        task = Task.detached(priority: .utility) { [weak store] in
            guard let edit = await field.observe(text), !Task.isCancelled else { return }
            await MainActor.run { [weak store] in
                guard !Task.isCancelled, let store, store.config.correctionMemory.enabled else { return }
                let manual = store.config.corrections
                store.config.correctionMemory.record(edit, manual: manual)
            }
        }
    }
}

/// A fixed start and a fixed number of characters after the dictation, in AX's UTF-16 coordinates.
struct DictationSpan {
    private let start: Int
    private let tail: Int
    private let length: Int

    init?(originalLength: Int, caret: NSRange, total: Int) {
        guard caret.length == 0, originalLength > 0, caret.location >= originalLength, caret.location <= total else { return nil }
        start = caret.location - originalLength
        tail = total - caret.location
        length = originalLength
    }

    func range(caret: NSRange, total: Int) -> CFRange? {
        guard total >= tail, total - tail >= start, caret.location >= start,
              caret.location <= total - tail, caret.length <= total - tail - caret.location else { return nil }
        let current = total - tail - start
        guard current > 0, abs(current - length) <= 32 else { return nil }
        return CFRange(location: start, length: current)
    }
}

/// Only the identity of the insertion target crosses queues. All further AX reads use a
/// freshly resolved reference on the worker, with a per-element timeout.
private struct DictationField: @unchecked Sendable {
    let element: AXUIElement
    let start: Int

    func observe(_ original: String) async -> LearnedEdit? {
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid > 0 else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
        let end = ContinuousClock.now + .seconds(20)
        var span: DictationSpan?
        var previous = original
        var stable = 0
        while !Task.isCancelled, ContinuousClock.now < end {
            guard let field = focusedField(in: app), let (caret, total) = coordinates(field) else { return nil }
            let initial = span == nil
            if initial {
                // The caret must have advanced by exactly what we inserted at the original selection.
                guard caret.location - original.utf16.count == start else { return nil }
                span = DictationSpan(originalLength: original.utf16.count, caret: caret, total: total)
            }
            guard var range = span?.range(caret: caret, total: total) else { return nil }
            if !initial && caret.length > 0 {
                stable = 0
            } else {
                guard let text = read(field, range: &range), !Task.isCancelled else { return nil }
                if initial && text != original { return nil }
                // Wait for typing / IME composition to settle. A single dictation gets one vote.
                if text == original || text != previous {
                    previous = text
                    stable = 0
                } else {
                    stable += 1
                    if stable == 2, let edit = LearnedEdit.detect(original: original, edited: text) {
                        return edit
                    }
                }
            }
            do { try await Task.sleep(for: .milliseconds(550)) } catch { return nil }
        }
        return nil
    }

    private func attributes(_ names: [String], of target: AXUIElement) -> [AnyObject]? {
        var values: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(target, names as CFArray, [], &values) == .success,
              let items = values as? [AnyObject], items.count == names.count else { return nil }
        return items
    }

    private func focusedField(in app: AXUIElement) -> AXUIElement? {
        guard !IsSecureEventInputEnabled(),
              let focus = attributes([kAXFrontmostAttribute, kAXFocusedUIElementAttribute], of: app),
              focus[0] as? Bool == true, CFGetTypeID(focus[1]) == AXUIElementGetTypeID(),
              CFEqual(element, focus[1]) else { return nil }
        let target = focus[1] as! AXUIElement
        AXUIElementSetMessagingTimeout(target, 0.08)
        return target
    }

    /// Missing optional flags are common. Timeouts and unexpected replies are not safe to ignore.
    private func absent(_ item: AnyObject) -> Bool {
        var error = AXError.failure
        return CFGetTypeID(item) == AXValueGetTypeID() &&
            AXValueGetValue(item as! AXValue, .axError, &error) &&
            (error == .attributeUnsupported || error == .noValue)
    }

    private func coordinates(_ field: AXUIElement) -> (NSRange, Int)? {
        let keys = [kAXRoleAttribute, kAXSubroleAttribute, "AXProtectedContent", kAXSizeAttribute,
                    kAXSelectedTextRangeAttribute, kAXNumberOfCharactersAttribute]
        var size = CGSize.zero
        var selection = CFRange()
        guard let a = attributes(keys, of: field),
              let role = a[0] as? String, [kAXTextAreaRole, kAXTextFieldRole, kAXComboBoxRole].contains(role),
              (a[1] as? String).map({ !$0.localizedCaseInsensitiveContains("secure") }) ?? absent(a[1]),
              (a[2] as? Bool).map({ !$0 }) ?? absent(a[2]),
              CFGetTypeID(a[3]) == AXValueGetTypeID(), AXValueGetValue(a[3] as! AXValue, .cgSize, &size),
              size.width > 0, size.height > 0,
              CFGetTypeID(a[4]) == AXValueGetTypeID(), AXValueGetValue(a[4] as! AXValue, .cfRange, &selection),
              let total = a[5] as? Int, selection.location >= 0, selection.length >= 0 else { return nil }
        return (NSRange(location: selection.location, length: selection.length), total)
    }

    private func read(_ field: AXUIElement, range: inout CFRange) -> String? {
        var value: CFTypeRef?
        guard !Task.isCancelled, !IsSecureEventInputEnabled(), let parameter = AXValueCreate(.cfRange, &range),
              AXUIElementCopyParameterizedAttributeValue(
                field, kAXStringForRangeParameterizedAttribute as CFString, parameter, &value
              ) == .success, let text = value as? String, text.utf16.count == range.length else { return nil }
        return text
    }
}
