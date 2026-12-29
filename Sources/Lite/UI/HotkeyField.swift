import AppKit
import SwiftUI

/// Click, press the shortcut, done. Escape cancels, Delete removes.
struct HotkeyField: View {
    let hotkeys: HotkeyService
    /// A single modifier such as right Option. Only the recording key supports it safely.
    var allowsLoneModifier = false
    @Binding var hotkey: UnifiedHotkey?
    /// Returns a reason when the shortcut is already in use.
    var conflict: (UnifiedHotkey) -> String? = { _ in nil }

    @State private var recording = false
    @State private var problem: String?
    @State private var monitor: Any?
    @State private var heldModifier: UInt16?

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack(spacing: 6) {
                Button { recording ? stop() : start() } label: {
                    Text(recording ? "按下快捷键" : hotkey?.title ?? "未设置").frame(minWidth: 110)
                }
                if hotkey != nil, !recording {
                    Button { hotkey = nil } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("移除快捷键").accessibilityLabel("移除快捷键")
                }
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.orange) }
        }
        .onDisappear(perform: stop)
        // Shortcuts are off while this field listens, so it must not keep listening behind another app.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
    }

    private func start() {
        problem = nil
        recording = true
        heldModifier = nil
        hotkeys.suspendMonitoring()
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { event in
            MainActor.assumeIsolated { handle(event) }
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        hotkeys.resumeMonitoring()
    }

    private func handle(_ event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if event.type == .flagsChanged {
            if event.keyCode == 0x3F {
                if event.modifierFlags.contains(.function) { heldModifier = 0x3F } else if heldModifier == 0x3F {
                    accept(UnifiedHotkey(keyCode: 0, modifierFlags: 0, isFn: true), lone: true)
                }
                return
            }
            // A modifier pressed and released alone.
            if HotkeyService.modifierFlagForKeyCode(event.keyCode) != nil {
                if flags.isEmpty, heldModifier == event.keyCode {
                    accept(UnifiedHotkey(keyCode: event.keyCode, modifierFlags: 0, isFn: false), lone: true)
                } else {
                    heldModifier = heldModifier == nil && !flags.isEmpty ? event.keyCode : 0
                }
                if flags.isEmpty { heldModifier = nil }
            }
            return
        }
        heldModifier = 0 // Another key was pressed, so a modifier released now was not alone.
        if flags.isEmpty, event.keyCode == 0x35 { return stop() }
        if flags.isEmpty, event.keyCode == 0x33 { hotkey = nil; return stop() }
        let isFunctionKey = event.specialKey.map { (0xF704...0xF726).contains($0.rawValue) } ?? false
        guard !flags.subtracting(.shift).isEmpty || isFunctionKey else { problem = "请加上 ⌘、⌥ 或 ⌃"; return }
        accept(UnifiedHotkey(keyCode: event.keyCode, modifierFlags: flags.rawValue, isFn: false), lone: false)
    }

    private func accept(_ new: UnifiedHotkey, lone: Bool) {
        if lone, !allowsLoneModifier { problem = "这里需要组合键，例如 ⌃⌥1"; return }
        if let reason = conflict(new) { problem = reason; return }
        hotkey = new
        stop()
    }
}

extension UnifiedHotkey {
    var title: String {
        HotkeyService.displayName(for: self).replacingOccurrences(of: "Right ", with: "右 ").replacingOccurrences(of: "Left ", with: "左 ")
    }
}
