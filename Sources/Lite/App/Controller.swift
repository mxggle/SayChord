import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine
import QwenASR

/// Hotkey → record → recognize → optional AI Action → deliver. One run at a time.
@MainActor
final class Controller: ObservableObject {
    enum Phase: Equatable {
        case idle
        case preparing
        case recording(since: Date)
        /// Stop was accepted. The recorder may still be finishing the last syllable.
        case stopping(at: Date)
        case transcribing
        case processing
        /// The text is in the app in front.
        case written
        case done(String)
        case notice(String)
        case failed(String)

        var isBusy: Bool {
            switch self {
            case .idle, .written, .done, .notice, .failed: false
            default: true
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    /// Name and icon of the running action, nil for plain dictation.
    @Published private(set) var action: Action?
    @Published private(set) var level: Float = 0

    let store: Store
    let library: ModelLibrary
    let recognizer: Recognizer
    let history: History
    let usageSync = UsageSync()
    let hotkeys: HotkeyService
    let recorder: AudioRecordingService
    let devices: AudioDeviceService
    let inserter = TextInsertionService()
    private let learner = CorrectionLearner()
    private var media: DictationMedia?
    let sounds = DictationSounds()
    var showPreview: ((_ title: String, _ text: String) -> Void)?

    private var run = 0
    /// Length of the recording this run works on, 0 for existing text.
    /// Length of the current recording, 0 for text that was already there.
    private(set) var recordedSeconds = 0.0
    private var lastCleanUp = Date()
    private var startTask: Task<Void, Error>?
    private var workTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []

    init(store: Store, history: History, library: ModelLibrary) {
        self.store = store
        self.history = history
        self.library = library
        recognizer = Recognizer(store: store, library: library)
        let guardService = AudioInputDeviceActivationGuard()
        recorder = AudioRecordingService(inputActivationGuard: guardService)
        devices = AudioDeviceService(inputActivationGuard: guardService)
        hotkeys = HotkeyService()
        hotkeys.hybridModifierHoldActivationDelay = 0.25
        hotkeys.discardPushToTalkRecordingOnExtraKeyPress = true

        recorder.$audioLevel.receive(on: DispatchQueue.main).sink { [weak self] in self?.level = $0 }.store(in: &cancellables)
        recorder.$recoveryError.receive(on: DispatchQueue.main).compactMap { $0 }.sink { [weak self] error in
            guard let self else { return }
            recorder.clearRecoveryError()
            switch phase {
            case .recording, .stopping: break
            default: return
            }
            hotkeys.cancelDictation()
            abandonRecording(keepAudio: true)
            finish(.failed("麦克风中断：\(error.localizedDescription)。已录的部分可在“历史”里重新识别"))
        }.store(in: &cancellables)
        // A kept recording lives as long as its history entry.
        recorder.updateRecoveryRetentionPolicy(.never)
        devices.$inputDevices.combineLatest(devices.$inputDevicePriorityList)
            .debounce(for: .milliseconds(50), scheduler: DispatchQueue.main)
            .sink { [weak self] _, _ in self?.configureInput() }.store(in: &cancellables)
        // The first model that arrives is used at once; a choice already made stays.
        library.$installed.dropFirst().sink { [weak self] installed in MainActor.assumeIsolated {
            guard let self, self.store.config.speech == nil, let new = installed.subtracting(self.library.installed).sorted().first else { return }
            self.store.config.speech = .qwen(folder: new)
        } }.store(in: &cancellables)
        store.$config.map { $0.playsSounds ? $0.dictationTone : nil }.removeDuplicates()
            .sink { [weak self] in self?.sounds.prepare($0) }.store(in: &cancellables)
        store.$config.map(\.correctionMemory.enabled).removeDuplicates().dropFirst()
            .sink { [weak self] enabled in
                if !enabled { self?.learner.stop() }
            }.store(in: &cancellables)
        store.$config.map(\.actions).removeDuplicates().dropFirst()
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.registerActionHotkeys() }.store(in: &cancellables)
    }

    func finishMediaPause() { media?.finishBeforeQuit() }

    // MARK: Hotkeys

    func startListening(onPalette: @escaping () -> Void) {
        hotkeys.onDictationStart = { [weak self] time in MainActor.assumeIsolated { self?.begin(nil, requestedAt: time) } }
        hotkeys.onDictationStop = { [weak self] in MainActor.assumeIsolated { self?.end() } }
        hotkeys.onWorkflowDictationStart = { [weak self] id, time in MainActor.assumeIsolated { self?.actionHotkey(id, time) } }
        hotkeys.onWorkflowTextProcessing = { [weak self] id in MainActor.assumeIsolated { self?.actionHotkey(id, HotkeyService.requestTimestamp()) } }
        hotkeys.onPromptPaletteToggle = { MainActor.assumeIsolated { onPalette() } }
        hotkeys.onCancelPressed = { [weak self] in MainActor.assumeIsolated { self?.cancel() } }
        // Another key while the recording key is held: the user meant a shortcut, not dictation.
        hotkeys.onPushToTalkInterruption = { [weak self] in MainActor.assumeIsolated {
            guard let self, self.startTask != nil else { return }
            // After a second of speech the key was an accident, and the words count more.
            if case .recording(let since) = self.phase, Date().timeIntervalSince(since) > 1 { return }
            self.hotkeys.cancelDictation()
            self.abandonRecording(keepAudio: false)
            self.finish(.idle)
        } }
        hotkeys.setup()
        registerActionHotkeys()
    }

    private func registerActionHotkeys() {
        hotkeys.registerWorkflowHotkeys(store.config.actions.compactMap { action in
            guard action.enabled, let hotkey = action.hotkey else { return nil }
            let speaks = action.input == .voice || action.input == .smart
            return (id: action.id, hotkey: hotkey, behavior: speaks ? .startDictation : .processSelectedText, recordingMode: .hybrid)
        })
    }

    private func actionHotkey(_ id: UUID, _ time: UInt64) {
        guard let action = store.config.actions.first(where: { $0.id == id }) else { return hotkeys.cancelDictation() }
        run(action, requestedAt: time)
    }

    // MARK: Entry points

    /// Runs an action on the input it is set to.
    func run(_ action: Action, requestedAt time: UInt64 = HotkeyService.requestTimestamp()) {
        if phase.isBusy {
            if action.input == .voice || action.input == .smart { startedWhileBusy() }
            return
        }
        switch action.input {
        case .voice:
            begin(action, requestedAt: time)
        case .smart:
            // Only a selection the app reports at once counts, so speaking never waits for ⌘C.
            if let text = readableSelection() {
                hotkeys.cancelDictation()
                process(text, with: action)
            } else {
                begin(action, requestedAt: time)
            }
        case .selection:
            hotkeys.cancelDictation()
            let id = newRun(action)
            workTask = Task {
                let text = await selectedText()
                guard id == run else { return }
                guard let text else { return finish(.notice("没有选中文字")) }
                process(text, with: action)
            }
        case .clipboard:
            hotkeys.cancelDictation()
            guard let text = clipboardText() else { return finish(.notice("剪贴板里没有可用的文字")) }
            process(text, with: action)
        }
    }

    func toggleDictation() { begin(nil, requestedAt: HotkeyService.requestTimestamp()) }

    /// The hotkey service does not know about recordings that the menu or the palette started, so its
    /// next press arrives as a start. It means stop.
    private func startedWhileBusy() {
        hotkeys.cancelDictation()
        switch phase {
        case .preparing, .recording: end()
        default: break
        }
    }

    func cancel() {
        hotkeys.cancelDictation()
        switch phase {
        case .preparing, .recording, .stopping:
            // A long recording is kept, a slip of the finger must not cost minutes of speech.
            let keep = recorder.totalBufferDuration > 30
            abandonRecording(keepAudio: keep)
            finish(.notice(keep ? "已取消，录音保留在“历史”里" : "已取消"))
        case .transcribing:
            workTask?.cancel()
            run += 1
            let keep = recordedSeconds > 30
            if keep { keepAudio(HistoryEntry(seconds: recordedSeconds, problem: "识别已取消")) } else { recorder.discardActiveRecoveryRecording() }
            finish(.notice(keep ? "已取消，录音保留在“历史”里" : "已取消"))
        case .processing:
            workTask?.cancel()
            run += 1
            finish(.notice(recordedSeconds > 0 ? "已取消，原文保留在“历史”里" : "已取消"))
        default: break
        }
    }

    // MARK: Text sources

    /// Selected text, never from a password field.
    private func readableSelection() -> String? {
        guard !IsSecureEventInputEnabled(), let text = inserter.getSelectedText(),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    func selectedText(quick: Bool = false) async -> String? {
        if let text = readableSelection() { return text }
        guard !IsSecureEventInputEnabled() else { return nil }
        let copied = await inserter.getTextSelectionViaCopy(quick: quick)
        return copied?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? copied : nil
    }

    /// Clipboard text, unless its app marked it as confidential.
    func clipboardText() -> String? {
        guard !ConfidentialClipboard.isMarked(.general), let text = NSPasteboard.general.string(forType: .string),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    // MARK: Recording

    private func newRun(_ action: Action?) -> Int {
        sounds.cancelPreview()
        learner.stop()
        run += 1
        recordedSeconds = 0
        hideTask?.cancel()
        self.action = action
        return run
    }

    private func configureInput() {
        let selection = devices.resolvedRecordingInputSelection()
        recorder.configureInputSelection(
            deviceID: selection.deviceID, deviceUID: selection.deviceUID, hasExplicitDeviceSelection: selection.hasExplicitDeviceSelection,
            usesBluetoothTransport: selection.usesBluetoothTransport, deviceName: selection.deviceName
        )
    }

    private func begin(_ action: Action?, requestedAt time: UInt64) {
        guard !phase.isBusy else { return startedWhileBusy() }
        if let missing = recognizer.missing {
            hotkeys.cancelDictation()
            return finish(.failed("\(missing)。请在设置的“模型”里选择"))
        }
        if let action, store.config.model(for: action) == nil {
            hotkeys.cancelDictation()
            return finish(.failed("“\(action.name)”还没有可用的 AI 模型。请在设置的“模型”里添加服务"))
        }
        guard recorder.hasMicrophonePermission else {
            hotkeys.cancelDictation()
            Task {
                let granted = await recorder.requestMicrophonePermission()
                finish(granted ? .notice("麦克风已允许，请再按一次开始") : .failed("没有麦克风权限。请在系统设置的“隐私与安全性”里允许"))
            }
            return
        }

        let id = newRun(action)
        phase = .preparing
        hotkeys.isCancellationAvailable = true
        configureInput()
        let start = recorder.beginRecordingStart(requestUptimeNanoseconds: time)
        startTask = start
        recognizer.prepare()
        Task {
            do {
                try await start.value
                guard id == run, phase == .preparing else { return }
                phase = .recording(since: Date())
                if startTask != nil, store.config.pausesMedia {
                    if media == nil { media = DictationMedia() }
                    media?.begin()
                }
                if startTask != nil { sounds.play(.start) }
            } catch {
                guard id == run else { return }
                hotkeys.cancelDictation()
                if error is CancellationError { return }
                finish(.failed("麦克风无法启动：\(error.localizedDescription)"))
            }
        }
    }

    private func end() {
        guard phase.isBusy, let start = startTask else { return }
        startTask = nil
        // Publish synchronously, before awaiting either startup or the release tail.
        phase = .stopping(at: Date())
        let id = run
        let action = action ?? store.config.dictationAction
        workTask = Task {
            // A very fast release can arrive while the microphone is still starting.
            guard (try? await start.value) != nil, id == run else { return }
            let samples = await recorder.stopRecording(policy: .finalizeShortSpeech(releaseTail: .hotkeyStop))
            guard id == run else { return }
            media?.end()
            sounds.play(.stop)
            recorder.flushActiveRecoveryRecording()
            let seconds = Double(samples.count) / 16_000
            recordedSeconds = seconds
            guard seconds >= 0.3 else {
                recorder.discardActiveRecoveryRecording()
                return finish(.notice("录音太短"))
            }
            await recognize(samples, seconds: seconds, action: action, id: id)
        }
    }

    private func abandonRecording(keepAudio keep: Bool) {
        media?.end()
        run += 1
        startTask?.cancel()
        startTask = nil
        recorder.cancelPendingRecordingStart()
        let seconds = recorder.totalBufferDuration
        Task {
            _ = await recorder.stopRecording(policy: .immediate)
            if keep { keepAudio(HistoryEntry(seconds: seconds, problem: "录音没有完成")) } else { recorder.discardActiveRecoveryRecording() }
        }
    }

    /// Keeps the recording and lists it in the history, where it can be transcribed again.
    private func keepAudio(_ entry: HistoryEntry) {
        var entry = entry
        // After a microphone failure the recorder has already put the file away by itself.
        guard let url = recorder.preserveActiveRecoveryRecordingResult().newlyPreservedURL ?? unlistedRecordings.first else { return }
        entry.audioPath = url.path
        entry.engine = recognizer.title
        history.save(entry)
    }

    private var unlistedRecordings: [URL] {
        let listed = history.audioPaths
        return recorder.recoveryRecordingURLs.filter { !listed.contains($0.path) }
    }

    // MARK: Recognition and AI

    /// Runs an existing recording through recognition, the action and delivery.
    func dictate(_ samples: [Float], with action: Action?) async {
        let id = newRun(action)
        recordedSeconds = Double(samples.count) / 16_000
        await recognize(samples, seconds: recordedSeconds, action: action, id: id)
    }

    private func recognize(_ samples: [Float], seconds: Double, action: Action?, id: Int) async {
        phase = .transcribing
        var entry = HistoryEntry(app: NSWorkspace.shared.frontmostApplication?.localizedName ?? "", action: action?.name ?? "", seconds: seconds)
        // Silence is not worth sending to a cloud service. The local model needs no such check: it
        // returns nothing for noise and still understands speech far too quiet to pass it.
        if recognizer.cloudHost != nil, estimatedSpeechSeconds(samples) < 0.1 { return giveUp(entry, "没有听到声音") }
        do {
            let result = try await recognizer.transcribe(samples)
            guard id == run else { return }
            entry.raw = WordRules.apply(store.config.corrections, to: result.text)
            entry.engine = result.engine
            entry.speechMs = result.milliseconds
        } catch {
            guard id == run, !(error is CancellationError) else { return }
            entry.problem = error.localizedDescription
            keepAudio(entry)
            return finish(.failed("识别失败：\(error.localizedDescription)。录音保留在“历史”里"))
        }
        guard !entry.raw.isEmpty else { return giveUp(entry, "没有识别出文字") }
        // From here on the text is safe, whatever happens to the AI step.
        entry.final = entry.raw
        history.save(entry)
        recorder.discardActiveRecoveryRecording()
        await transform(entry, with: action, output: action?.output ?? .insert, id: id)
    }

    /// Nothing was understood. Everything longer than an accidental press stays in the history.
    private func giveUp(_ entry: HistoryEntry, _ reason: String) {
        guard entry.seconds >= 1 else {
            recorder.discardActiveRecoveryRecording()
            return finish(.notice(reason))
        }
        var entry = entry
        entry.problem = reason
        keepAudio(entry)
        finish(.notice("\(reason)，录音保留在“历史”里"))
    }

    /// Runs an action on text that already exists.
    func process(_ text: String, with action: Action) {
        guard !phase.isBusy else { return }
        guard store.config.model(for: action) != nil else {
            return finish(.failed("“\(action.name)”还没有可用的 AI 模型。请在设置的“模型”里添加服务"))
        }
        let id = newRun(action)
        hotkeys.isCancellationAvailable = true
        let app = NSWorkspace.shared.frontmostApplication
        workTask = Task {
            await transform(HistoryEntry(raw: text, app: app?.localizedName ?? "", action: action.name), with: action, output: action.output, id: id, target: app)
        }
    }

    private func transform(_ start: HistoryEntry, with action: Action?, output: Action.Output, id: Int, target: NSRunningApplication? = nil) async {
        var entry = start
        entry.final = entry.raw
        let fromText = entry.seconds == 0
        let automatic = !fromText && self.action == nil
        let quick = automatic && action.map { QuickCleanup.supports($0, config: store.config) } == true
        if quick && !QuickCleanup.needsRequest(entry.raw) {
            entry.action = ""
        } else if let action {
            phase = .processing
            let began = ContinuousClock.now
            do {
                guard let ai = store.config.model(for: action) else { throw AIError(message: "没有可用的 AI 模型") }
                let client = AIClient(ai.service)
                let answer: String
                if quick {
                    answer = try await QuickCleanup.complete(client, text: entry.raw, terms: store.config.terms)
                } else {
                    answer = try await client.complete(
                        model: ai.model, system: PromptBuilder.system(action, terms: store.config.terms),
                        user: PromptBuilder.user(entry.raw), timeout: 15 + Double(entry.raw.count) / 100
                    )
                }
                guard id == run else { return }
                let clean = PromptBuilder.clean(answer)
                guard !clean.isEmpty else { throw AIError(message: "\(ai.service.name) 返回了空内容") }
                if action.isLightCleanup, let problem = LightCleanup.problem(source: entry.raw, result: clean) {
                    entry.problem = problem
                } else {
                    entry.final = clean
                }
            } catch is QuickCleanup.TimedOut {
                guard id == run, !Task.isCancelled else { return }
                // A deadline is expected on slow connections. Keep the original text.
                entry.problem = QuickCleanup.timeoutNote
            } catch {
                guard id == run, !(error is CancellationError) else { return }
                entry.problem = "AI 处理失败：\(error.localizedDescription)"
            }
            entry.aiMs = (ContinuousClock.now - began).ms
        }
        // Text the user already has must not be replaced by itself after a failure.
        if fromText, !entry.problem.isEmpty { return finish(.failed(entry.problem)) }
        // Run after any optional cleanup. Neither the ASR nor the AI request needs these local pairs.
        let learns = automatic && output == .insert && store.config.correctionMemory.enabled
        if learns { entry.final = store.config.correctionMemory.apply(to: entry.final, manual: store.config.corrections) }
        await deliver(entry, output: output, title: action?.name ?? "听写", target: target, id: id, learns: learns)
    }

    private func deliver(_ entry: HistoryEntry, output: Action.Output, title: String, target: NSRunningApplication?, id: Int, learns: Bool) async {
        history.save(entry)
        if Date().timeIntervalSince(lastCleanUp) > 86_400 { cleanUpHistory() }
        let used = switch output {
        case .insert, .append: "已写入原文"
        case .copy: "已复制原文"
        case .preview: "窗口里是原文"
        }
        let failure = entry.problem.isEmpty || entry.problem == QuickCleanup.timeoutNote ? nil : "\(entry.problem)。\(used)"
        // The selection belongs to the app it came from. If another app is in front now, show the result instead.
        let moved = target != nil && NSWorkspace.shared.frontmostApplication?.processIdentifier != target?.processIdentifier
        switch output {
        case .preview:
            showPreview?(title, entry.final)
            finish(failure.map(Phase.failed) ?? .idle)
        case _ where moved && output != .copy:
            showPreview?(title, entry.final)
            finish(.notice("当前应用已切换，结果放在窗口里"))
        case .copy:
            copy(entry.final)
            finish(failure.map(Phase.failed) ?? .done("已复制"))
        case .insert, .append:
            if output == .append, target != nil { collapseSelection(); try? await Task.sleep(for: .milliseconds(60)) }
            let text = output == .append && target != nil ? "\n" + entry.final : entry.final
            do {
                var field: (element: AXUIElement, start: Int)?
                let result = try await inserter.insertText(
                    text, preserveClipboard: store.config.preservesClipboard, detectMissedTextField: true,
                    onVerifiedField: { field = ($0, $1) }
                )
                guard id == run else { return }
                if result == .copiedToClipboard {
                    finish(.notice("已复制，按 ⌘V 粘贴。允许“辅助功能”后可自动写入"))
                } else if result.missedTextField {
                    copy(entry.final)
                    finish(.notice("没有找到输入框，已复制，可按 ⌘V 粘贴"))
                } else {
                    finish(failure.map(Phase.failed) ?? .written)
                    if learns, let field { learner.watch(text, in: field.element, start: field.start, store: store) }
                }
            } catch {
                copy(entry.final)
                finish(.failed("写入失败，已复制，可按 ⌘V 粘贴"))
            }
        }
    }

    func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        if !phase.isBusy { finish(.notice("已复制")) }
    }

    /// Right arrow: puts the cursor behind the selection.
    private func collapseSelection() {
        for down in [true, false] {
            CGEvent(keyboardEventSource: CGEventSource(stateID: .combinedSessionState), virtualKey: 0x7C, keyDown: down)?.post(tap: .cghidEventTap)
        }
    }

    // MARK: Kept recordings

    /// Transcribes a kept recording again. The text goes to the history and the clipboard, not into the app in front.
    func retry(_ entry: HistoryEntry) {
        guard !phase.isBusy else { return }
        let id = newRun(nil)
        phase = .transcribing
        workTask = Task {
            do {
                let url = URL(fileURLWithPath: entry.audioPath)
                let samples = try await Task.detached { try Recognizer.samples(from: url) }.value
                let result = try await recognizer.transcribe(samples)
                guard id == run else { return }
                guard !result.text.isEmpty else { throw AIError(message: "没有识别出文字") }
                var fixed = entry
                fixed.raw = WordRules.apply(store.config.corrections, to: result.text)
                fixed.final = store.config.correctionMemory.apply(to: fixed.raw, manual: store.config.corrections)
                fixed.engine = result.engine
                fixed.speechMs = result.milliseconds
                fixed.problem = ""
                fixed.audioPath = ""
                history.save(fixed)
                recorder.discardRecoveryRecording(at: url)
                copy(fixed.final)
                finish(.done("已重新识别并复制"))
            } catch {
                guard id == run else { return }
                finish(.failed("识别失败：\(error.localizedDescription)"))
            }
        }
    }

    /// Deletes entries past the chosen age together with their kept recordings.
    func cleanUpHistory() {
        lastCleanUp = Date()
        for path in history.purge(olderThanDays: store.config.historyDays) { recorder.discardRecoveryRecording(at: URL(fileURLWithPath: path)) }
    }

    /// Lists recordings that a crash or forced quit left behind.
    func listRescuedRecordings() {
        for url in unlistedRecordings {
            let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? Date()
            let file = try? AVAudioFile(forReading: url)
            let seconds = file.map { Double($0.length) / $0.fileFormat.sampleRate } ?? 0
            history.save(HistoryEntry(date: date, seconds: seconds, problem: "应用意外退出，录音已保留", audioPath: url.path))
        }
    }

    // MARK: Feedback

    private func finish(_ result: Phase) {
        phase = result
        level = 0
        hotkeys.isCancellationAvailable = false
        let seconds: Double
        switch result {
        case .written, .done: seconds = 0.9
        case .notice: seconds = 2.5
        case .failed: seconds = 6
        default: action = nil; return
        }
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            phase = .idle
            action = nil
        }
    }

    /// For pictures of the overlay.
    func show(_ phase: Phase, action: Action? = nil, level: Float = 0) {
        self.action = action
        self.level = level
        self.phase = phase
    }
}
