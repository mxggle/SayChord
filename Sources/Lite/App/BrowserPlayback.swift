import AppKit
import ApplicationServices

/// Uses SayChord's existing Accessibility permission. No scripts, tab activation or browser extension.
final class BrowserPlayback {
    private let app: AXUIElement
    private var page: AXUIElement?
    private var button: AXUIElement?
    private var deadline = ContinuousClock.now

    init(pid: pid_t) {
        app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.08)
    }

    static func supports(_ bundle: String) -> Bool {
        ["com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.google.Chrome", "com.microsoft.edgemac",
         "org.mozilla.firefox", "com.brave.Browser", "company.thebrowser.Browser", "com.vivaldi.Vivaldi"].contains(bundle)
    }

    // Recognize a dedicated media button, not e.g. "Play playlist" or "Pause notifications".
    static func playing(label: String) -> Bool? {
        let text = label.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .replacingOccurrences(of: "（", with: "(").replacingOccurrences(of: "）", with: ")")
        let command = text.hasSuffix("(k)") ? String(text.dropLast(3)).trimmingCharacters(in: .whitespaces) : text
        switch command {
        case "pause", "pause video", "暂停", "暫停", "暂停播放", "暫停播放", "一時停止": return true
        case "play", "play video", "播放", "继续播放", "繼續播放", "再生": return false
        default: return nil
        }
    }

    static func mediaKey(url: URL, title: String) -> String? {
        guard url.scheme == "https", let host = url.host()?.lowercased(), !title.isEmpty else { return nil }
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let path = url.path
        if host == "youtube.com" || host.hasSuffix(".youtube.com") {
            if path == "/watch", let id = components?.queryItems?.first(where: { $0.name == "v" })?.value, !id.isEmpty {
                return host + "/" + id + "\n" + title
            }
            guard path.hasPrefix("/shorts/") || path.hasPrefix("/live/") || path.hasPrefix("/embed/") else { return nil }
        } else if host == "bilibili.com" || host.hasSuffix(".bilibili.com") {
            guard path.hasPrefix("/video/") || path.hasPrefix("/bangumi/play/") else { return nil }
        } else if host == "vimeo.com" || host == "player.vimeo.com" {
            guard Int(url.lastPathComponent) != nil else { return nil }
        } else { return nil }
        return url.absoluteString + "\n" + title
    }

    func read() -> PlaybackSnapshot? {
        guard AXIsProcessTrusted() else { return nil }
        deadline = .now.advanced(by: .milliseconds(180))
        if let state = readWindow() { return state }
        // WebKit sometimes builds the accessibility tree lazily on its first query.
        guard page == nil, ContinuousClock.now.advanced(by: .milliseconds(65)) < deadline else { return nil }
        Thread.sleep(forTimeInterval: 0.06)
        return readWindow()
    }

    private func readWindow() -> PlaybackSnapshot? {
        guard let window = attribute(app, kAXFocusedWindowAttribute) ?? attribute(app, kAXMainWindowAttribute),
              CFGetTypeID(window) == AXUIElementGetTypeID() else { return nil }
        let root = window as! AXUIElement
        guard let web = find(root, role: "AXWebArea", limit: 90, matches: { self.track($0) != nil }) else { return nil }
        // A retained tab can still answer queries after a switch. Require the visible page too.
        if let page, let button { return CFEqual(page, web) ? snapshot(web, button) : nil }
        guard let play = findButton(web), let result = snapshot(web, play) else { return nil }
        page = web
        button = play
        return result
    }

    private func snapshot(_ web: AXUIElement, _ control: AXUIElement) -> PlaybackSnapshot? {
        guard let id = track(web), let playing = playing(control) else { return nil }
        return PlaybackSnapshot(track: id, playing: playing)
    }

    private func track(_ web: AXUIElement) -> String? {
        guard let url = attribute(web, kAXURLAttribute) as? URL else { return nil }
        // WebKit can expose the document title in AXDescription with an empty AXTitle.
        for key in [kAXTitleAttribute, kAXDescriptionAttribute] {
            if let title = attribute(web, key) as? String, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return Self.mediaKey(url: url, title: title)
            }
        }
        return nil
    }

    private func playing(_ button: AXUIElement) -> Bool? {
        for key in [kAXDescriptionAttribute, kAXTitleAttribute, kAXHelpAttribute] {
            if let title = attribute(button, key) as? String, let value = Self.playing(label: title) { return value }
        }
        return nil
    }

    private func attribute(_ item: AXUIElement, _ key: String) -> CFTypeRef? {
        guard ContinuousClock.now < deadline else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, key as CFString, &value) == .success else { return nil }
        return value
    }

    private func findButton(_ web: AXUIElement) -> AXUIElement? {
        let search: [String: Any] = ["AXSearchKey": "AXButtonSearchKey", "AXResultsLimit": 40,
                                     "AXDirection": "AXDirectionNext"]
        var result: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(web, "AXUIElementsForSearchPredicate" as CFString,
                                                      search as CFDictionary, &result) == .success,
           let buttons = result as? [AXUIElement],
           let button = buttons.first(where: { playing($0) != nil }) { return button }
        return find(web, role: kAXButtonRole, limit: 170, matches: { self.playing($0) != nil })
    }

    private func find(_ root: AXUIElement, role: String, limit: Int, matches: (AXUIElement) -> Bool) -> AXUIElement? {
        var nodes = [root]
        var i = 0
        while i < nodes.count && i < limit && ContinuousClock.now < deadline {
            let item = nodes[i]
            i += 1
            guard let kind = attribute(item, kAXRoleAttribute) as? String else { continue }
            if kind == role, matches(item) { return item }
            if kind == "AXWebArea" && i > 1 { continue }
            if kind == kAXButtonRole || kind == kAXTextFieldRole || kind == kAXStaticTextRole || kind == kAXToolbarRole { continue }
            var children: CFArray?
            if AXUIElementCopyAttributeValues(item, kAXChildrenAttribute as CFString, 0, 32, &children) == .success,
               let items = children as? [AXUIElement] { nodes.append(contentsOf: items.prefix(max(0, limit - nodes.count))) }
        }
        return nil
    }
}
