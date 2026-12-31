import AppKit
import Darwin
import QwenASR
import SwiftUI

/// The number Activity Monitor shows as "Memory".
func footprintMB() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
}

private func msSinceProcessStart() -> Double {
    var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
    var mib = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    sysctl(&mib, 4, &info, &size, nil, 0)
    let start = info.kp_proc.p_starttime
    return (Date().timeIntervalSince1970 - Double(start.tv_sec) - Double(start.tv_usec) / 1_000_000) * 1000
}

/// LITE_BENCH=<seconds>: prints launch time, then idle memory and processor time after that wait, and quits.
@MainActor
func reportLaunch() {
    DispatchQueue.main.async {
        let ready = msSinceProcessStart()
        let wait = Double(ProcessInfo.processInfo.environment["LITE_BENCH"] ?? "") ?? 4, before = clock()
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            let busy = Double(clock() - before) / Double(CLOCKS_PER_SEC) / wait * 100
            print(String(format: "ready=%.0f ms, idle memory=%.1f MB, idle processor=%.2f %%", ready, footprintMB(), busy))
            exit(0)
        }
    }
}

/// Commands for checks without the user interface:
/// --transcribe <model folder> <audio>… [--terms a,b], --dictate <model folder> <audio>…, --snapshot <folder> and
/// --cleanup <text file, one dictation per line> <kind:model[:effort[:tier]]>…
@MainActor
enum CommandLineChecks {
    static func run(_ arguments: [String]) async -> Bool {
        switch arguments.dropFirst().first {
        case "--transcribe": await transcribe(Array(arguments.dropFirst(2)))
        case "--dictate": await dictate(Array(arguments.dropFirst(2)))
        case "--cleanup": await cleanup(Array(arguments.dropFirst(2)))
        case "--snapshot": await snapshot(URL(fileURLWithPath: arguments[2]))
        case "--film": await film(URL(fileURLWithPath: arguments[2]))
        default: return false
        }
        return true
    }

    private static func transcribe(_ arguments: [String]) async {
        var files = Array(arguments.dropFirst()), terms: [String] = []
        if let i = files.firstIndex(of: "--terms") { terms = files[i + 1].components(separatedBy: ","); files.removeSubrange(i...(i + 1)) }
        let store = Store(), folder = URL(fileURLWithPath: arguments[0])
        store.config.speech = .qwen(folder: folder.lastPathComponent)
        store.config.terms = terms
        let recognizer = Recognizer(store: store, library: ModelLibrary(directory: folder.deletingLastPathComponent()))
        print(String(format: "start memory=%.0f MB", footprintMB()))
        for file in files {
            do {
                let samples = try Recognizer.samples(from: URL(fileURLWithPath: file))
                let result = try await recognizer.transcribe(samples)
                print(String(format: "%@ audio=%.1fs took=%dms memory=%.0fMB %@", (file as NSString).lastPathComponent, Double(samples.count) / 16_000, result.milliseconds, footprintMB(), WordRules.apply(store.config.corrections, to: result.text)))
            } catch { print("\(file): \(error.localizedDescription)") }
        }
        recognizer.unload()
        try? await Task.sleep(for: .seconds(1))
        print(String(format: "unloaded memory=%.0f MB", footprintMB()))
    }

    /// Compares models for automatic cleanup. It sends only the lines of the file, and reads the
    /// configured services and their keys without changing or printing them.
    private static func cleanup(_ arguments: [String]) async {
        let settings = AppConstants.appSupportDirectory.appendingPathComponent("config.json")
        guard let lines = try? String(contentsOfFile: arguments[0], encoding: .utf8).split(separator: "\n").map(String.init),
              let data = try? Data(contentsOf: settings), let config = try? JSONDecoder().decode(Config.self, from: data)
        else { return print("cannot read the text file or the settings") }
        for spec in arguments.dropFirst() {
            let parts = spec.components(separatedBy: ":")
            guard parts.count > 1, let service = config.services.first(where: { $0.kind.rawValue == parts[0] }) else { print("\(spec): no such service"); continue }
            let client = AIClient(service)
            var times: [Int] = []
            print("== \(spec)")
            for line in lines {
                let began = ContinuousClock.now
                do {
                    let answer = PromptBuilder.clean(try await client.complete(
                        model: parts[1], system: PromptBuilder.system(Action.presets[0], terms: []), user: PromptBuilder.user(line), timeout: 15,
                        fastCleanup: true, effort: parts.count > 2 ? parts[2] : nil, tier: parts.count > 3 ? parts[3] : nil
                    ))
                    times.append((ContinuousClock.now - began).ms)
                    print("\(times.last!) ms, sends: \(QuickCleanup.needsRequest(line)), check: \(LightCleanup.problem(source: line, result: answer) ?? "ok")\n  \(line)\n  → \(answer)")
                } catch { print("failed: \(error.localizedDescription)") }
            }
            times.sort()
            if !times.isEmpty { print("median \(times[times.count / 2]) ms, slowest \(times.last!) ms, \(times.count) of \(lines.count) answered") }
        }
    }

    /// Real recognition, the first action and the history. The result is printed, not typed anywhere.
    private static func dictate(_ arguments: [String]) async {
        let store = Store(), history = History(), folder = URL(fileURLWithPath: arguments[0])
        store.config.speech = .qwen(folder: folder.lastPathComponent)
        let controller = Controller(store: store, history: history, library: ModelLibrary(directory: folder.deletingLastPathComponent()))
        controller.showPreview = { print("  result: \($1)") }
        let phases = controller.$phase.sink { print("  \($0)") }
        defer { phases.cancel() }
        var action = store.config.actions[0]
        action.output = .preview
        for file in arguments.dropFirst() {
            print((file as NSString).lastPathComponent)
            guard let samples = try? Recognizer.samples(from: URL(fileURLWithPath: file)) else { continue }
            await controller.dictate(samples, with: action)
            if let e = history.latest { print("  history: raw=\(e.raw) | final=\(e.final) | problem=\(e.problem) | asr=\(e.speechMs) ai=\(e.aiMs)") }
        }
    }

    private static func save(_ view: some View, _ size: CGSize, _ name: String, _ folder: URL) {
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(.background))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: size.width, height: size.height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        host.layoutSubtreeIfNeeded()
        guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: image)
        try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(name).png"))
        window.close()
    }

    private static let sampleApp = OverlayModel.App(name: "Notes", icon: NSWorkspace.shared.icon(forFile: "/System/Applications/Notes.app"))

    /// Saves the overlay's movement as numbered pictures, 30 per second. Without a folder ("-") it only plays, to measure what drawing costs.
    private static func film(_ folder: URL) async {
        let saves = folder.lastPathComponent != "-"
        if saves { try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        let store = Store(), controller = Controller(store: store, history: History(), library: ModelLibrary())
        let overlay = OverlayModel(controller: controller), since = Date(timeIntervalSinceNow: 0.3)
        let host = NSHostingView(rootView: OverlayView(model: overlay))
        host.frame = CGRect(x: 0, y: 0, width: 520, height: 90)
        let window = NSWindow(contentRect: host.frame.offsetBy(dx: -3000, dy: 0), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.isOpaque = false
        window.backgroundColor = .clear
        window.contentView = host
        if !saves {
            // It has to be on the screen to be drawn at full speed.
            window.setFrameOrigin(.zero)
            window.alphaValue = 0.02
            window.ignoresMouseEvents = true
        }
        window.orderFrontRegardless()
        let polish = store.config.actions[0]
        let steps: [(at: Double, phase: Controller.Phase, action: Action?)] = [
            (0.1, .preparing, nil), (0.3, .recording(since: since), nil), (3.0, .stopping(at: since.addingTimeInterval(2.7)), nil), (3.2, .transcribing, nil), (3.5, .written, nil), (4.4, .idle, nil),
            (5.0, .preparing, polish), (5.2, .recording(since: since.addingTimeInterval(4.9)), polish), (7.4, .stopping(at: since.addingTimeInterval(7.1)), polish), (7.6, .transcribing, polish),
            (7.9, .processing, polish), (9.4, .failed("AI 处理失败：OpenAI 连接超时。已写入原文"), polish), (11.4, .idle, nil),
        ]
        var next = 0, frame = 0
        let start = Date(), before = clock()
        while frame < 354 {
            let now = Date().timeIntervalSince(start)
            if next < steps.count, now >= steps[next].at {
                let step = steps[next]
                next += 1
                controller.show(step.phase, action: step.action)
                if step.phase == .idle {
                    overlay.isShown = false
                    Task { try? await Task.sleep(for: .milliseconds(250)); overlay.clear() }
                } else {
                    overlay.show(step.phase)
                    overlay.app = sampleApp
                    overlay.isShown = true
                }
            }
            if case .recording = overlay.phase {
                controller.show(overlay.phase, action: overlay.action, level: Float(0.45 + 0.4 * sin(now * 9) * sin(now * 2.3)))
            }
            if now >= Double(frame) / 30 {
                if saves, let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                    host.cacheDisplay(in: host.bounds, to: image)
                    try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent(String(format: "%04d.png", frame)))
                }
                frame += 1
            }
            try? await Task.sleep(for: .milliseconds(saves ? 4 : 33))
        }
        if !saves { print(String(format: "processor=%.1f %% over %.0f s", Double(clock() - before) / Double(CLOCKS_PER_SEC) / Date().timeIntervalSince(start) * 100, Date().timeIntervalSince(start))) }
    }

    /// Saves a picture of every settings page.
    private static func snapshot(_ folder: URL) async {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let store = Store()
        let controller = Controller(store: store, history: History(), library: ModelLibrary())
        controller.hotkeys.reloadHotkeysFromDefaults()
        let palette = Palette.Model()
        palette.actions = store.config.actions
        palette.sources = [.selection, .clipboard, .voice]
        palette.source = .selection
        palette.texts = [.selection: "お世話になっております。明日の打ち合わせの件ですが、"]
        save(PaletteView(model: palette) { _ in }, CGSize(width: 520, height: 400), "palette", folder)
        save(ActionEditor(action: store.config.actions[4], controller: controller, store: store), CGSize(width: 540, height: 520), "action", folder)
        save(CorrectionEditor(text: "TypePlus と Whisper の違いを調べてください。", store: store, wrong: "TypePlus", right: "Typeless"), CGSize(width: 540, height: 550), "correction", folder)
        save(TermImportView(store: store, lines: "SayChord\nSupabase\nGitHub"), CGSize(width: 480, height: 360), "terms", folder)
        save(ServiceEditor(service: AIService(kind: .custom), store: store), CGSize(width: 500, height: 330), "service", folder)
        let states: [(String, Controller.Phase, Action?)] = [
            ("recording", .recording(since: Date(timeIntervalSinceNow: -7)), store.config.actions[2]), ("recognizing", .transcribing, nil),
            ("processing", .processing, store.config.actions[0]), ("written", .written, nil), ("copied", .done("已复制"), nil),
            ("notice", .notice("没有识别出文字，录音保留在“历史”里"), nil),
            ("failed", .failed("AI 处理失败：OpenAI 连接超时。已写入原文"), nil),
        ]
        for state in states {
            controller.show(state.1, action: state.2, level: 0.8)
            let overlay = OverlayModel(controller: controller)
            overlay.show(state.1)
            overlay.app = sampleApp
            overlay.isShown = true
            save(OverlayView(model: overlay), CGSize(width: 520, height: 90), "overlay-\(state.0)", folder)
        }
        controller.show(.idle)
        for page in SettingsView.Page.allCases {
            let window = NSWindow(contentRect: NSRect(x: -3000, y: 0, width: 820, height: 600), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentViewController = NSHostingController(rootView: SettingsView(controller: controller, updater: Updater(), page: page))
            window.setContentSize(NSSize(width: 820, height: 600))
            window.orderFrontRegardless()
            // Lists load on the main queue, so this has to leave it free.
            try? await Task.sleep(for: .seconds(1))
            // Scrolling content is missing from a picture of the window, so its full length is drawn by itself.
            var views = [window.contentView].compactMap { $0 }, scrolling: [NSView] = []
            while let view = views.popLast() {
                if let document = (view as? NSScrollView)?.documentView { scrolling.append(document) } else { views += view.subviews }
            }
            for (i, view) in scrolling.enumerated() where view.bounds.width > 300 {
                guard let image = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { continue }
                view.cacheDisplay(in: view.bounds, to: image)
                try? image.representation(using: .png, properties: [:])?.write(to: folder.appendingPathComponent("\(page.rawValue)-\(i).png"))
            }
            window.close()
        }
    }
}
