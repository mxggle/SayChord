import AppKit
import Combine
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private var controller: Controller!
    private var overlay: Overlay!
    private var palette: Palette!
    private let updater = Updater()
    private let preview = PreviewWindow()
    private var statusItem: NSStatusItem!
    private var settings: NSWindow?
    private var cancellables: Set<AnyCancellable> = []

    func applicationWillFinishLaunching(_: Notification) {
        NSApp.mainMenu = MainMenu.make(target: self, openSettings: #selector(openSettings))
    }

    func applicationDidFinishLaunching(_: Notification) {
        let store = Store()
        controller = Controller(store: store, history: History(), library: ModelLibrary())
        overlay = Overlay(controller: controller)
        palette = Palette(controller: controller)
        updater.isBusy = { [controller] in controller?.phase.isBusy == true }
        if ProcessInfo.processInfo.environment["LITE_BENCH"] == nil { updater.checkDaily() }
        controller.showPreview = { [preview] in preview.show(title: $0, text: $1) }

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        _ = busyIcon
        updateIcon(.idle)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        controller.$phase.map(\.isBusy).removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self.map { $0.updateIcon($0.controller.phase) } }
        }.store(in: &cancellables)

        if !store.config.finishedSetup { setDefaults(store) }
        controller.startListening { [weak self] in self?.palette.toggle() }
        if ProcessInfo.processInfo.environment["LITE_BENCH"] != nil { reportLaunch() }
        // Not needed for the first dictation, so it waits until the app is ready.
        DispatchQueue.main.async { [self] in
            controller.cleanUpHistory()
            controller.listRescuedRecordings()
            controller.usageSync.start(controller)
            if !store.config.finishedSetup || !controller.inserter.isAccessibilityGranted, ProcessInfo.processInfo.environment["LITE_BENCH"] == nil { showSettings(userInitiated: false) }
            store.config.finishedSetup = true
        }
    }

    /// First launch only. The recording key differs from TypeWhisper's right Control, so both can run.
    private func setDefaults(_ store: Store) {
        controller.hotkeys.updateHotkey(UnifiedHotkey(keyCode: 0x3D, modifierFlags: 0, isFn: false), for: .hybrid)
        controller.hotkeys.updateHotkey(
            UnifiedHotkey(keyCode: 0x31, modifierFlags: NSEvent.ModifierFlags([.control, .shift]).rawValue, isFn: false), for: .promptPalette
        )
    }

    private lazy var idleIcon: NSImage? = {
        let icon = Bundle.main.image(forResource: "StatusTemplate")
        icon?.size = NSSize(width: 22, height: 18)
        icon?.isTemplate = true
        icon?.accessibilityDescription = "SayChord"
        return icon
    }()

    private lazy var busyIcon: NSImage? = {
        guard let url = Bundle.main.url(forResource: "SayChordBusy", withExtension: "svg"),
              let icon = NSImage(contentsOf: url) else { return nil }
        icon.size = NSSize(width: 22, height: 17.4)
        icon.isTemplate = false
        icon.accessibilityDescription = "SayChord"
        return icon
    }()

    private func updateIcon(_ phase: Controller.Phase) {
        let image = phase.isBusy ? busyIcon : idleIcon
        statusItem.button?.image = image ?? NSImage(systemSymbolName: phase.isBusy ? "waveform.circle.fill" : "waveform", accessibilityDescription: "SayChord")
        statusItem.button?.toolTip = "SayChord"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let store = controller.store
        func add(_ title: String, _ action: Selector?, key: String = "", on: Bool? = nil, to target: NSMenu? = nil, value: Any? = nil) {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            item.representedObject = value
            if let on { item.state = on ? .on : .off }
            (target ?? menu).addItem(item)
        }
        switch controller.phase {
        case .preparing, .recording: add("结束录音", #selector(toggleDictation))
        case .stopping, .transcribing, .processing: add("正在处理…", nil)
        default: add("开始听写", #selector(toggleDictation))
        }
        add("Actions 面板…", #selector(openPalette))
        add("复制最近一条", controller.history.latest == nil ? nil : #selector(copyLatest))
        menu.addItem(.separator())
        add("识别：\(controller.recognizer.title)", nil)
        if let target = store.config.dictationTarget {
            add(target.isLocal ? "听写后自动整理（本机）" : "听写后自动整理（文字发送到 \(target.name)）", #selector(toggleCleanup), on: store.config.cleansDictation)
        }
        let microphones = NSMenu()
        let chosen = controller.devices.inputDevicePriorityList.first?.uid
        add("跟随系统", #selector(chooseMicrophone), on: chosen == nil, to: microphones, value: "")
        for device in controller.devices.inputDevices {
            add(controller.devices.displayName(for: device), #selector(chooseMicrophone), on: chosen == device.uid, to: microphones, value: device.uid)
        }
        let item = NSMenuItem(title: "麦克风", action: nil, keyEquivalent: "")
        item.submenu = microphones
        menu.addItem(item)
        menu.addItem(.separator())
        if let release = updater.available { add("有新版本 \(release.version)…", #selector(openUpdateSettings)) }
        add("设置…", #selector(openSettings), key: ",")
        add("退出 SayChord", #selector(quit), key: "q")
    }

    @objc private func toggleDictation() { controller.toggleDictation() }
    @objc private func openPalette() { palette.toggle() }
    @objc private func copyLatest() { if let text = controller.history.latest?.final { controller.copy(text) } }
    @objc private func toggleCleanup() { controller.store.config.cleansDictation.toggle() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func chooseMicrophone(_ sender: NSMenuItem) {
        guard let uid = sender.representedObject as? String else { return }
        uid.isEmpty ? controller.devices.clearInputDevicePriorityList() : controller.devices.selectInputDeviceAsPrimary(uid)
    }

    @objc private func openSettings() { showSettings(userInitiated: true, page: .overview) }
    @objc private func openUpdateSettings() { showSettings(userInitiated: true) }

    private func showSettings(userInitiated: Bool, page: SettingsView.Page = .general) {
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
        if settings == nil {
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 820, height: 600), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            window.title = "SayChord"
            window.collectionBehavior.insert(.moveToActiveSpace)
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentViewController = NSHostingController(rootView: SettingsView(controller: controller, updater: updater, page: page))
            window.setContentSize(NSSize(width: 820, height: 600))
            window.center()
            settings = window
        }
        // Let the status menu dismiss and the Dock policy change settle. Order the
        // requested window first: activating a menu-bar app without a key window
        // can leave its first window behind the previously active application.
        DispatchQueue.main.async { [weak self, weak window = settings] in
            guard let window, self?.settings === window else { return }
            if NSApp.isHidden { NSApp.unhideWithoutActivation() }
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
            guard !NSApp.isActive else { return }
            if userInitiated {
                // A status-item click can leave the previous app active even after
                // the window is visible. Only an explicit open should take focus.
                window.orderFrontRegardless()
                NSApp.activate(ignoringOtherApps: true)
            } else {
                NSApp.activate()
            }
        }
    }

    /// The window is built again next time, so its memory is free while it is closed.
    func windowWillClose(_ notification: Notification) {
        guard let closing = notification.object as? NSWindow, closing === settings else { return }
        settings = nil
        DispatchQueue.main.async { [self] in
            closing.contentViewController = nil
            // A second menu click may already have opened another window.
            if settings == nil { NSApp.setActivationPolicy(.accessory) }
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows: Bool) -> Bool {
        openSettings()
        return false
    }

    func applicationWillTerminate(_: Notification) {
        controller.finishMediaPause()
        controller.inserter.flushPendingClipboardRestore()
        controller.recorder.waitForPendingRecoveryPreservation()
    }
}
