import AppKit
import SwiftUI

/// Search and run an Action from anywhere. The panel takes keys without activating Lite, so the
/// selection in the other app stays.
@MainActor
final class Palette {
    enum Source: Hashable {
        case selection, clipboard, voice
        var title: String {
            switch self {
            case .selection: "选中的文字"
            case .clipboard: "剪贴板"
            case .voice: "语音"
            }
        }
        var icon: String {
            switch self {
            case .selection: "text.cursor"
            case .clipboard: "doc.on.clipboard"
            case .voice: "mic"
            }
        }
    }

    @MainActor
    final class Model: ObservableObject {
        @Published var search = "" { didSet { index = 0 } }
        @Published var index = 0
        @Published var sources: [Source] = [.voice]
        @Published var source = Source.voice
        @Published var texts: [Source: String] = [:]
        var actions: [Action] = []

        var matches: [Action] {
            let words = search.lowercased().split(separator: " ")
            return actions.filter { action in words.allSatisfy { action.name.lowercased().contains($0) } }
        }
    }

    private final class KeyPanel: NSPanel {
        var onKey: ((NSEvent) -> Bool)?
        private let edit = MainMenu.edit()
        override var canBecomeKey: Bool { true }
        override func sendEvent(_ event: NSEvent) {
            if event.type == .keyDown, onKey?(event) == true { return }
            super.sendEvent(event)
        }
        /// The panel has the keys while another app stays active, so it does not rely on the main menu.
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            super.performKeyEquivalent(with: event) || edit.performKeyEquivalent(with: event)
        }
    }

    private var panel: KeyPanel?
    private let controller: Controller
    private let model = Model()
    private var resign: NSObjectProtocol?

    init(controller: Controller) { self.controller = controller }

    func toggle() {
        if panel != nil { return close() }
        guard !controller.phase.isBusy else { return }
        Task {
            // Read the selection before the panel appears, while the other app has the keys.
            let selection = await controller.selectedText(quick: true)
            let clipboard = controller.clipboardText()
            model.texts = [.selection: selection, .clipboard: clipboard].compactMapValues { $0 }
            model.sources = [selection.map { _ in .selection }, clipboard.map { _ in .clipboard }, .voice].compactMap { $0 }
            // The clipboard is offered but never the silent default.
            model.source = selection != nil ? .selection : .voice
            model.actions = controller.store.config.actions.filter(\.enabled)
            model.search = ""
            open()
        }
    }

    private func open() {
        let panel = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 400), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: PaletteView(model: model) { [weak self] in self?.run($0) })
        panel.onKey = { [weak self] in self?.handle($0) ?? false }
        let mouse = NSEvent.mouseLocation
        if let area = (NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main)?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: area.midX - 260, y: area.midY - 120))
        }
        self.panel = panel
        panel.makeKeyAndOrderFront(nil)
        resign = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func close() {
        if let resign { NotificationCenter.default.removeObserver(resign) }
        resign = nil
        panel?.orderOut(nil)
        panel = nil
    }

    private func handle(_ event: NSEvent) -> Bool {
        // While an input method composes text, Return and the arrows belong to it.
        if let editor = panel?.firstResponder as? NSTextView, editor.hasMarkedText() { return false }
        let count = model.matches.count
        switch event.keyCode {
        case 0x35: close()
        case 0x7D: if count > 0 { model.index = (model.index + 1) % count }
        case 0x7E: if count > 0 { model.index = (model.index + count - 1) % count }
        case 0x30:
            let i = model.sources.firstIndex(of: model.source) ?? 0
            model.source = model.sources[(i + 1) % model.sources.count]
        case 0x24, 0x4C: if model.matches.indices.contains(model.index) { run(model.matches[model.index]) }
        default: return false
        }
        return true
    }

    private func run(_ action: Action) {
        let source = model.source, text = model.texts[source]
        close()
        Task {
            // Let the other app take the keys back before anything is typed into it.
            try? await Task.sleep(for: .milliseconds(80))
            if let text { controller.process(text, with: action) } else {
                var spoken = action
                spoken.input = .voice
                controller.run(spoken)
            }
        }
    }
}

struct PaletteView: View {
    @ObservedObject var model: Palette.Model
    let run: (Action) -> Void
    @FocusState private var focused: Bool

    var body: some View {
        VStack(spacing: 0) {
            TextField("搜索 Action", text: $model.search)
                .textFieldStyle(.plain).font(.system(size: 18)).padding(16).focused($focused)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 2) {
                        ForEach(Array(model.matches.enumerated()), id: \.element.id) { i, action in
                            Button { run(action) } label: {
                                HStack(spacing: 10) {
                                    Image(systemName: action.icon).frame(width: 22)
                                    Text(action.name)
                                    Spacer()
                                    if let hotkey = action.hotkey {
                                        Text(hotkey.title).foregroundStyle(.secondary).font(.system(size: 12))
                                    }
                                }
                                .padding(.horizontal, 10).padding(.vertical, 7)
                                .background(i == model.index ? AnyShapeStyle(.selection.opacity(0.35)) : AnyShapeStyle(.clear), in: RoundedRectangle(cornerRadius: 6))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).id(i)
                        }
                        if model.matches.isEmpty { Text("没有匹配的 Action").foregroundStyle(.secondary).padding(30) }
                    }
                    .padding(8)
                }
                .onChange(of: model.index) { _, new in proxy.scrollTo(new) }
            }
            Divider()
            HStack(spacing: 8) {
                Image(systemName: model.source.icon)
                Text(model.source.title)
                if let text = model.texts[model.source] {
                    Text(text.replacingOccurrences(of: "\n", with: " ")).lineLimit(1).truncationMode(.tail).foregroundStyle(.secondary)
                }
                Spacer()
                if model.sources.count > 1 { Text("Tab 切换来源").foregroundStyle(.secondary) }
            }
            .font(.system(size: 12)).padding(.horizontal, 16).padding(.vertical, 10)
        }
        .frame(width: 520, height: 400)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.separator))
        .onAppear { focused = true }
    }
}

/// Shows a result before it goes anywhere.
@MainActor
final class PreviewWindow {
    private var window: NSWindow?
    private var observer: NSObjectProtocol?

    func show(title: String, text: String) {
        let window = window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 340), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = title
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: PreviewView(text: text) { [weak window] in window?.close() })
        if self.window == nil { window.center() }
        self.window = window
        observer = observer ?? NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.window = nil
                if let observer = self?.observer { NotificationCenter.default.removeObserver(observer) }
                self?.observer = nil
            }
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
}

private struct PreviewView: View {
    @State var text: String
    let close: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 12) {
            TextEditor(text: $text).font(.system(size: 14)).scrollContentBackground(.hidden)
            Button("复制并关闭") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                close()
            }
            .keyboardShortcut(.defaultAction)
        }
        .padding(16)
    }
}
