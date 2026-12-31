import AppKit
import AVFoundation
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    enum Page: String, CaseIterable, Identifiable {
        case overview, general, models, actions, dictionary, history
        var id: String { rawValue }
        var title: String {
            switch self {
            case .overview: "概览"
            case .general: "通用"
            case .models: "模型"
            case .actions: "Actions"
            case .dictionary: "词典"
            case .history: "历史"
            }
        }
        var icon: String {
            switch self {
            case .overview: "chart.bar.xaxis"
            case .general: "gearshape"
            case .models: "cpu"
            case .actions: "wand.and.sparkles"
            case .dictionary: "character.book.closed"
            case .history: "clock"
            }
        }
    }

    let controller: Controller
    let updater: Updater
    @State var page = Page.general

    var body: some View {
        NavigationSplitView {
            List(Page.allCases, selection: Binding(get: { page }, set: { page = $0 ?? page })) { page in
                Label(page.title, systemImage: page.icon).tag(page)
            }
            .navigationSplitViewColumnWidth(170)
        } detail: {
            Group {
                switch page {
                case .overview: RecordingOverview(history: controller.history, sync: controller.usageSync)
                case .general: GeneralPage(controller: controller, store: controller.store, devices: controller.devices, updater: updater)
                case .models: ModelsPage(store: controller.store, library: controller.library, recognizer: controller.recognizer)
                case .actions: ActionsPage(controller: controller, store: controller.store)
                case .dictionary: DictionaryPage(store: controller.store)
                case .history: HistoryPage(controller: controller, store: controller.store, history: controller.history)
                }
            }
            .navigationTitle(page.title)
        }
        .frame(minWidth: 720, minHeight: 480)
    }
}

/// Title on the left, control on the right, both centred. LabeledContent aligns the first text
/// lines instead, which leaves buttons sitting too high in their row.
private struct SettingRow<Control: View>: View {
    let title: String
    let detail: String?
    let control: Control

    init(_ title: String, detail: String? = nil, @ViewBuilder control: () -> Control) {
        self.title = title
        self.detail = detail
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 12)
            control
        }
    }
}

// MARK: General

private struct GeneralPage: View {
    let controller: Controller
    @ObservedObject var store: Store
    @ObservedObject var devices: AudioDeviceService
    let updater: Updater
    @State private var microphone = AVAudioApplication.recordPermission.undetermined
    @State private var accessibility = false
    @State private var loginItem = SMAppService.mainApp.status
    @State private var loginProblem: String?
    @State private var busy = false
    @State private var recordingKey: UnifiedHotkey?
    @State private var paletteKey: UnifiedHotkey?

    private var hotkeys: HotkeyService { controller.hotkeys }

    var body: some View {
        Form {
            if let problem = store.loadProblem { Label(problem, systemImage: "exclamationmark.triangle") }
            if microphone != .granted || !accessibility {
                Section("需要的权限") {
                    if microphone == .undetermined {
                        SettingRow("麦克风") {
                            Button("允许") { Task { _ = await controller.recorder.requestMicrophonePermission(); refresh() } }
                        }
                    } else if microphone == .denied {
                        SettingRow("麦克风", detail: "在系统设置里允许后，需要重新打开应用") {
                            Button("打开系统设置") { open("Privacy_Microphone") }
                        }
                    }
                    if !accessibility {
                        SettingRow("辅助功能", detail: "用于全局快捷键和写入文字") {
                            Button("打开系统设置") { controller.inserter.requestAccessibilityPermission() }
                        }
                    }
                }
            }
            Section("快捷键") {
                SettingRow("录音", detail: "轻点开始，再点结束；或按住说话。Esc 取消") {
                    HotkeyField(hotkeys: hotkeys, allowsLoneModifier: true, hotkey: slot(.hybrid, $recordingKey), conflict: { used($0, except: .hybrid) })
                }
                SettingRow("Actions 面板") {
                    HotkeyField(hotkeys: hotkeys, hotkey: slot(.promptPalette, $paletteKey), conflict: { used($0, except: .promptPalette) })
                }
            }
            Section("录音") {
                Picker("麦克风", selection: Binding(
                    get: { devices.inputDevicePriorityList.first?.uid ?? "" },
                    set: { $0.isEmpty ? devices.clearInputDevicePriorityList() : devices.selectInputDeviceAsPrimary($0) }
                )) {
                    Text("跟随系统").tag("")
                    ForEach(devices.inputDevices) { Text(devices.displayName(for: $0)).tag($0.uid) }
                    if let chosen = devices.inputDevicePriorityList.first, !devices.inputDevices.contains(where: { $0.uid == chosen.uid }) {
                        Text("\(chosen.name)（未连接）").tag(chosen.uid)
                    }
                }
                Toggle("开始和结束时播放提示音", isOn: $store.config.playsSounds)
                if store.config.playsSounds {
                    SettingRow("提示音风格") {
                        Picker("提示音风格", selection: $store.config.dictationTone) {
                            ForEach(DictationTone.allCases, id: \.self) { tone in
                                Text(tone.title).tag(tone)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                        Button {
                            guard !controller.phase.isBusy else { return }
                            controller.sounds.preview()
                        } label: {
                            Label("试听", systemImage: "play.fill").labelStyle(.titleAndIcon)
                        }
                        .help("依次试听开始和结束提示音")
                    }
                    .disabled(busy)
                    .onReceive(controller.$phase.map(\.isBusy).removeDuplicates()) { busy = $0 }
                    .onDisappear { controller.sounds.cancelPreview() }
                }
                SettingRow("录音时暂停媒体", detail: "结束后仅自动继续同一内容。无法确认时需手动播放。") {
                    Toggle("录音时暂停媒体", isOn: $store.config.pausesMedia).labelsHidden()
                }
            }
            Section("写入") {
                SettingRow("写入后恢复剪贴板", detail: "原来复制的内容不会被听写覆盖") {
                    Toggle("写入后恢复剪贴板", isOn: $store.config.preservesClipboard).labelsHidden()
                }
            }
            Section {
                SettingRow("登录时打开", detail: loginItem == .requiresApproval ? "还需要在系统设置的“登录项”里允许" : loginProblem) {
                    Toggle("登录时打开", isOn: Binding(get: { loginItem == .enabled || loginItem == .requiresApproval }, set: setLoginItem)).labelsHidden()
                }
            }
            UpdateSection(updater: updater)
            Section("关于 SayChord") {
                SettingRow("开发者") {
                    Link("@szyproto · X", destination: URL(string: "https://x.com/szyproto")!)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: refresh)
        .task { while !Task.isCancelled { try? await Task.sleep(for: .seconds(2)); refresh() } }
    }

    private func refresh() {
        // AVCaptureDevice keeps the answer from launch, so ask the API that also requests the permission.
        microphone = AVAudioApplication.shared.recordPermission
        loginItem = SMAppService.mainApp.status
        let granted = controller.inserter.isAccessibilityGranted
        // The shortcuts need the permission; pick it up without a restart.
        if granted, !accessibility { hotkeys.reloadHotkeysFromDefaults() }
        accessibility = granted
        recordingKey = hotkeys.hotkeys(for: .hybrid).first
        paletteKey = hotkeys.hotkeys(for: .promptPalette).first
    }

    private func setLoginItem(_ on: Bool) {
        loginProblem = nil
        do { on ? try SMAppService.mainApp.register() : try SMAppService.mainApp.unregister() } catch { loginProblem = error.localizedDescription }
        loginItem = SMAppService.mainApp.status
    }

    private func slot(_ type: HotkeySlotType, _ state: Binding<UnifiedHotkey?>) -> Binding<UnifiedHotkey?> {
        Binding(get: { state.wrappedValue }, set: { new in
            state.wrappedValue = new
            if let new { hotkeys.updateHotkey(new, for: type) } else { hotkeys.clearHotkey(for: type) }
        })
    }

    private func used(_ key: UnifiedHotkey, except type: HotkeySlotType) -> String? {
        if hotkeys.isHotkeyAssigned(key, excluding: type) != nil { return "已经用于另一个功能" }
        guard let id = hotkeys.isHotkeyAssignedToWorkflow(key, excludingWorkflowId: nil) else { return nil }
        return "已经用于“\(store.config.actions.first { $0.id == id }?.name ?? "Action")”"
    }

    private func open(_ pane: String) {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)")!)
    }
}

private struct UpdateSection: View {
    @ObservedObject var updater: Updater
    var body: some View {
        Section("更新") {
            SettingRow("当前版本 \(Updater.currentVersion)", detail: detail) {
                switch updater.state {
                case .checking, .installing: ProgressView().controlSize(.small)
                case .available(let release): Button("更新并重启") { Task { await updater.install(release) } }.buttonStyle(.borderedProminent)
                default: Button("检查更新") { Task { await updater.check() } }
                }
            }
        }
    }

    private var detail: String? {
        switch updater.state {
        case .idle: "每天检查一次 GitHub 公开版本，点击更新后才会安装"
        case .checking: "正在检查…"
        case .upToDate: "已经是最新版本"
        case .available(let release): "有新版本 \(release.version)"
        case .installing: "正在下载并检查签名…"
        case .failed(let reason): reason
        }
    }
}

// MARK: Models

private struct ModelsPage: View {
    @ObservedObject var store: Store
    @ObservedObject var library: ModelLibrary
    @ObservedObject var recognizer: Recognizer
    @State private var importable: [ModelLibrary.Found] = []
    @State private var importing = false
    @State private var editing: AIService?
    @State private var deleting: String?

    var body: some View {
        Form {
            Section("语音识别") {
                Picker("使用", selection: $store.config.speech) {
                    if store.config.speech == nil { Text("未选择").tag(SpeechChoice?.none) }
                    ForEach(library.installed.sorted(), id: \.self) { folder in
                        Text("本机 · \(title(folder))").tag(SpeechChoice?.some(.qwen(folder: folder)))
                    }
                    if case .qwen(let folder) = store.config.speech, !library.installed.contains(folder) {
                        Text("\(title(folder))（还没有安装）").tag(store.config.speech)
                    }
                    if #available(macOS 26.0, *) { Text("本机 · Apple 语音").tag(SpeechChoice?.some(.apple)) }
                    ForEach(cloudChoices, id: \.self) { choice in
                        Text("云端 · \(store.config.service(choice.serviceID)?.name ?? "") · \(choice.model.isEmpty ? "手动填写模型" : choice.model)").tag(SpeechChoice?.some(.cloud(choice)))
                    }
                }
                if case .cloud(let choice) = store.config.speech {
                    TextField("模型名称", text: Binding(get: { choice.model }, set: { store.config.speech = .cloud(ModelChoice(serviceID: choice.serviceID, model: $0)) }), prompt: Text("whisper-1"))
                }
                Picker("语言", selection: $store.config.language) {
                    Text("自动").tag(String?.none)
                    ForEach(Recognizer.languages, id: \.code) { Text($0.title).tag(String?.some($0.code)) }
                }
                if let host = recognizer.cloudHost { Label("录音会发送到 \(host)", systemImage: "cloud").foregroundStyle(.secondary) }
                if let detail = vocabularyDetail {
                    let pack = VocabularyPack.development
                    SettingRow(pack.title, detail: detail) {
                        Toggle(pack.title, isOn: $store.config.usesVocabularyPack).labelsHidden()
                    }
                } else if store.config.speech == .apple {
                    Text("Apple 语音会跳过词包，切回支持的模型后自动恢复。").foregroundStyle(.secondary)
                }
            }
            Section("本地模型") {
                ForEach(rows, id: \.folder) { row in
                    SettingRow(row.title, detail: row.detail) {
                        if let progress = library.progress[row.folder] {
                            ProgressView(value: progress).frame(width: 120)
                            Button("停止") { library.cancelDownload(row.folder) }
                        } else if library.installed.contains(row.folder) {
                            Button("删除", role: .destructive) { deleting = row.folder }
                        } else if let known = row.known {
                            Button("下载") { library.download(known) }
                        }
                    }
                }
                ForEach(importable) { found in
                    SettingRow(title(found.folder), detail: "TypeWhisper 已下载。直接使用，不多占空间") {
                        Button("使用") {
                            importing = true
                            Task {
                                do {
                                    try await library.importModel(found)
                                    store.config.speech = .qwen(folder: found.folder)
                                } catch { library.problem = "无法使用这个模型：\(error.localizedDescription)" }
                                importable = library.importable()
                                importing = false
                            }
                        }.disabled(importing)
                    }
                }
                if let problem = library.problem { Label(problem, systemImage: "exclamationmark.triangle") }
                Picker("不用时释放内存", selection: $store.config.unloadAfterMinutes) {
                    Text("2 分钟后").tag(2); Text("10 分钟后").tag(10); Text("30 分钟后").tag(30); Text("从不").tag(0)
                }
            }
            Section("AI 服务") {
                ForEach(store.config.services) { service in
                    SettingRow(service.name, detail: service.isLocal ? "本机" : service.host) {
                        Toggle("启用", isOn: enabled(service.id)).labelsHidden()
                        Button("编辑") { editing = service }
                    }
                }
                SettingRow("添加服务") {
                    Menu("选择") { ForEach(ServiceKind.allCases) { kind in Button(kind.title) { editing = AIService(kind: kind) } } }.fixedSize()
                }
                if !store.config.services.isEmpty { ModelPicker(title: "默认模型", empty: "未选择", services: store.config.services, choice: $store.config.defaultModel) }
                if store.config.cleansDictation, let target = store.config.dictationTarget, !target.isLocal {
                    Label("听写后自动整理已开启，文字会发送到 \(target.name)", systemImage: "cloud").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { library.refresh(); importable = library.importable() }
        .sheet(item: $editing) { ServiceEditor(service: $0, store: store) }
        .confirmationDialog("把这个模型移到废纸篓？", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("移到废纸篓", role: .destructive) {
                guard let folder = deleting else { return }
                recognizer.unload()
                library.delete(folder)
                if store.config.speech == .qwen(folder: folder) { store.config.speech = nil }
            }
        } message: { Text("TypeWhisper 自己的模型文件不受影响。") }
    }

    private struct Row { let folder: String, title: String, detail: String, known: ModelLibrary.Known? }

    private var rows: [Row] {
        let found = Set(importable.map(\.folder))
        let known = ModelLibrary.known.filter { !found.contains($0.folder) }
            .map { Row(folder: $0.folder, title: $0.title, detail: library.installed.contains($0.folder) ? "已安装 · \($0.size)" : $0.size, known: $0) }
        let others = library.installed.subtracting(ModelLibrary.known.map(\.folder)).sorted().map { Row(folder: $0, title: $0, detail: "已安装", known: nil) }
        return known + others
    }

    private func title(_ folder: String) -> String { ModelLibrary.known.first { $0.folder == folder }?.title ?? folder }

    private var vocabularyDetail: String? {
        let pack = VocabularyPack.development
        switch store.config.speech {
        case .qwen: return "随模型自动适配 · Qwen 在本机使用精简词包。\n" + pack.localWords.joined(separator: "、")
        case .cloud(let choice):
            guard let service = store.config.service(choice.serviceID), service.kind.canTranscribe,
                  !choice.model.isEmpty else { return nil }
            let method = SpeechVocabulary.supportsKeywords(service, model: choice.model) ? "关键词" : "提示词"
            return "随模型自动适配 · 启用后随录音发送给 \(service.host)（\(method)）。\n" + pack.words.joined(separator: "、")
        case .apple, nil: return nil
        }
    }

    /// Speech models the services offer, plus the one in use.
    private var cloudChoices: [ModelChoice] {
        var list = store.config.services.filter { $0.enabled && $0.kind.canTranscribe }.flatMap { service in
            service.models.filter { model in
                let name = model.lowercased()
                return name.contains("transcribe") || name.contains("whisper")
            }.map { ModelChoice(serviceID: service.id, model: $0) } + [ModelChoice(serviceID: service.id, model: "")]
        }
        if case .cloud(let current) = store.config.speech, !list.contains(current) { list.append(current) }
        return list
    }

    private func enabled(_ id: UUID) -> Binding<Bool> {
        Binding(get: { store.config.services.first { $0.id == id }?.enabled ?? false }, set: { on in
            guard let i = store.config.services.firstIndex(where: { $0.id == id }) else { return }
            store.config.services[i].enabled = on
        })
    }
}

/// Service first, then a model from its list or typed by hand.
struct ModelPicker: View {
    let title: String
    let empty: String
    let services: [AIService]
    @Binding var choice: ModelChoice?

    var body: some View {
        Picker(title, selection: Binding(get: { choice?.serviceID }, set: { id in
            choice = id.map { id in ModelChoice(serviceID: id, model: services.first { $0.id == id }?.models.first ?? "") }
        })) {
            Text(empty).tag(UUID?.none)
            ForEach(services.filter { $0.enabled || $0.id == choice?.serviceID }) { Text($0.name).tag(UUID?.some($0.id)) }
            if let id = choice?.serviceID, !services.contains(where: { $0.id == id }) { Text("服务已删除，请重新选择").tag(UUID?.some(id)) }
        }
        if let current = choice {
            HStack {
                TextField("模型名称", text: Binding(get: { current.model }, set: { choice = ModelChoice(serviceID: current.serviceID, model: $0) }))
                let models = services.first { $0.id == current.serviceID }?.models ?? []
                if !models.isEmpty {
                    Menu("选择") { ForEach(models, id: \.self) { name in Button(name) { choice = ModelChoice(serviceID: current.serviceID, model: name) } } }.fixedSize()
                }
            }
        }
    }
}

struct ServiceEditor: View {
    @State var service: AIService
    @ObservedObject var store: Store
    @State private var key = ""
    @State private var hasKey = false
    @State private var testing = false
    @State private var result: (ok: Bool, text: String)?
    @Environment(\.dismiss) private var dismiss

    private var exists: Bool { store.config.services.contains { $0.id == service.id } }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                TextField("名称", text: $service.name)
                TextField("地址", text: $service.baseURL, prompt: Text("https://example.com/v1"))
                SecureField("API Key", text: $key, prompt: Text(hasKey ? "已保存在钥匙串" : service.isLocal ? "本机服务通常不需要" : "粘贴 API Key"))
                HStack {
                    Button("测试连接并获取模型") { test() }.disabled(testing || service.baseURL.isEmpty)
                    if testing { ProgressView().controlSize(.small) }
                    if let result { Label(result.text, systemImage: result.ok ? "checkmark.circle" : "exclamationmark.triangle").foregroundStyle(result.ok ? .green : .orange) }
                }
            }
            .formStyle(.grouped)
            HStack {
                if exists { Button("删除服务", role: .destructive) { remove() } }
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") { save() }.keyboardShortcut(.defaultAction).disabled(service.name.isEmpty || service.baseURL.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 500, height: 330)
        .onAppear { hasKey = Keychain.key(for: service.id) != nil }
    }

    private func test() {
        testing = true
        result = nil
        Task {
            do {
                let models = try await AIClient(service, key: key.isEmpty ? nil : key).listModels()
                service.models = models
                result = (true, "连接正常，\(models.count) 个模型")
            } catch { result = (false, error.localizedDescription) }
            testing = false
        }
    }

    private func save() {
        if !key.isEmpty, !Keychain.setKey(key, for: service.id) { result = (false, "API Key 无法写入钥匙串"); return }
        if let i = store.config.services.firstIndex(where: { $0.id == service.id }) { store.config.services[i] = service } else { store.config.services.append(service) }
        dismiss()
    }

    private func remove() {
        Keychain.setKey("", for: service.id)
        store.config.services.removeAll { $0.id == service.id }
        if store.config.defaultModel?.serviceID == service.id { store.config.defaultModel = nil }
        // Actions keep pointing at the deleted service and report it. Following the default model
        // instead could send local text to a cloud service.
        if case .cloud(let choice) = store.config.speech, choice.serviceID == service.id { store.config.speech = nil }
        dismiss()
    }
}

// MARK: Actions

private struct ActionsPage: View {
    let controller: Controller
    @ObservedObject var store: Store
    @State private var editing: Action?

    var body: some View {
        Form {
            Section {
                SettingRow("听写后自动整理", detail: cleanupNote) {
                    Toggle("听写后自动整理", isOn: $store.config.cleansDictation).labelsHidden()
                }
                if store.config.cleansDictation {
                    Picker("使用", selection: $store.config.dictationActionID) {
                        ForEach(store.config.actions.filter(\.enabled)) { Text($0.name).tag(UUID?.some($0.id)) }
                    }
                }
            }
            Section {
                ForEach($store.config.actions) { $action in
                    HStack(spacing: 10) {
                        Image(systemName: action.icon).frame(width: 22)
                        Button(action.name) { editing = action }.buttonStyle(.plain)
                        Spacer()
                        Text(modelName(action)).foregroundStyle(.secondary).lineLimit(1)
                        if let hotkey = action.hotkey { Text(hotkey.title).monospaced() }
                        Toggle("启用", isOn: $action.enabled).labelsHidden().toggleStyle(.switch).controlSize(.mini)
                        Button { editing = action } label: { Image(systemName: "chevron.right") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel("编辑 \(action.name)")
                    }
                    .contextMenu {
                        Button("复制一份") { duplicate(action) }
                        Button("删除", role: .destructive) { store.config.actions.removeAll { $0.id == action.id } }
                    }
                }
                .onMove { store.config.actions.move(fromOffsets: $0, toOffset: $1) }
                HStack {
                    Button("新建 Action") { editing = Action(name: "", icon: "sparkles", prompt: "") }
                    Spacer()
                    if Action.presets.contains(where: { preset in !store.config.actions.contains { $0.id == preset.id } }) {
                        Button("恢复已删除的内置 Action") {
                            store.config.actions += Action.presets.filter { preset in !store.config.actions.contains { $0.id == preset.id } }
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .sheet(item: $editing) { ActionEditor(action: $0, controller: controller, store: store) }
    }

    /// Says plainly where dictated text will go.
    private var cleanupNote: String {
        guard store.config.actions.contains(where: { $0.id == store.config.dictationActionID && $0.enabled }) else { return "所选的 Action 已停用或删除，现在不会整理" }
        guard let target = store.config.dictationTarget else { return "先在“模型”里添加 AI 服务并选择默认模型" }
        if let action = store.config.actions.first(where: { $0.id == store.config.dictationActionID }),
           QuickCleanup.supports(action, config: store.config) {
            return "简短清晰的句子直接写入。较长或需要整理的文字会发送到 OpenAI，等待 2 到 6 秒仍未完成就使用原文。"
        }
        return target.isLocal ? "文字只在本机处理" : "开启后，每次听写的文字都会发送到 \(target.name)"
    }

    private func modelName(_ action: Action) -> String {
        guard let model = action.model?.model else { return "默认模型" }
        return model.isEmpty ? "没有填写模型" : model
    }

    private func duplicate(_ action: Action) {
        var copy = action
        copy.id = UUID()
        copy.name += " 副本"
        copy.hotkey = nil
        store.config.actions.append(copy)
    }
}

struct ActionEditor: View {
    @State var action: Action
    let controller: Controller
    @ObservedObject var store: Store
    @Environment(\.dismiss) private var dismiss

    private static let icons = [
        "sparkles", "wand.and.sparkles", "bubble.left.and.bubble.right", "briefcase", "chevron.left.forwardslash.chevron.right",
        "character.book.closed", "terminal", "checklist", "envelope", "globe", "pencil", "text.quote", "list.bullet", "lightbulb",
    ]

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    HStack {
                        Menu { ForEach(Self.icons, id: \.self) { icon in Button { action.icon = icon } label: { Image(systemName: icon) } } } label: { Image(systemName: action.icon) }
                            .fixedSize().accessibilityLabel("图标")
                        TextField("名称", text: $action.name, prompt: Text("例如：翻译成英文")).labelsHidden()
                    }
                    TextEditor(text: $action.prompt).font(.system(size: 13)).frame(height: 130).scrollContentBackground(.hidden).accessibilityLabel("提示词")
                } footer: { if action.prompt.isEmpty { Text("写下要对文字做什么，中文、日文或英文都可以。").foregroundStyle(.secondary) } }
                Section {
                    SettingRow("快捷键") {
                        HotkeyField(hotkeys: controller.hotkeys, hotkey: $action.hotkey, conflict: used)
                    }
                    Picker("处理什么", selection: $action.input) { ForEach(Action.Input.allCases) { Text($0.title).tag($0) } }
                    Picker("结果放到", selection: $action.output) { ForEach(Action.Output.allCases) { Text($0.title).tag($0) } }
                    ModelPicker(title: "模型", empty: "跟随默认模型", services: store.config.services, choice: $action.model)
                }
            }
            .formStyle(.grouped)
            HStack {
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存") {
                    if let i = store.config.actions.firstIndex(where: { $0.id == action.id }) { store.config.actions[i] = action } else { store.config.actions.append(action) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(action.name.isEmpty || action.prompt.isEmpty)
            }
            .padding(16)
        }
        .frame(width: 540, height: 520)
    }

    private func used(_ key: UnifiedHotkey) -> String? {
        if controller.hotkeys.isHotkeyAssignedToGlobalSlot(key) != nil { return "已经用于另一个功能" }
        return store.config.actions.first { $0.id != action.id && $0.hotkey?.conflicts(with: key) == true }.map { "已经用于“\($0.name)”" }
    }
}

// MARK: Dictionary

private struct DictionaryPage: View {
    @ObservedObject var store: Store
    @State private var term = ""
    @State private var addingTerms = false
    @State private var clearingMemory = false
    @State private var wrong = ""
    @State private var right = ""

    private var draft: CorrectionDraft { CorrectionDraft(wrong: wrong, right: right, includeTerm: false) }

    var body: some View {
        Form {
            Section {
                SettingRow("自动纠错学习", detail: "同一错词改对 3 次，从下次听写起自动替换。") {
                    Toggle("自动纠错学习", isOn: $store.config.correctionMemory.enabled).labelsHidden()
                }
                ForEach(store.config.correctionMemory.entries) { item in
                    let pair = item.correction
                    LabeledContent {
                        Text(item.learned ? (store.config.correctionMemory.enabled ? "已记住" : "已暂停") : "学习中 · \(item.count)/3")
                            .foregroundStyle(.secondary)
                        remove("忘记 \(pair.wrong)") { store.config.correctionMemory.forget(item.id) }
                    } label: { Text("\(pair.wrong) → \(pair.right)") }
                }
                if !store.config.correctionMemory.entries.isEmpty {
                    Button("清空学习记录…", role: .destructive) { clearingMemory = true }
                }
            } header: { Text("本机学习") } footer: {
                Text("写入后 20 秒内，仅检查原输入框里的听写片段。密码框和无法验证的输入框会跳过。错词和进度仅存本机，关闭后暂停学习和替换。").foregroundStyle(.secondary)
            }
            Section {
                ForEach(store.config.terms, id: \.self) { term in
                    LabeledContent(term) { remove("删除 \(term)") { store.config.terms.removeAll { $0 == term } } }
                }
                HStack {
                    TextField("新名词", text: $term, prompt: Text("新名词，例如 Supabase").foregroundStyle(.secondary)).labelsHidden().onSubmit(addTerm)
                    Button("添加", action: addTerm).disabled(store.config.newTerms(term).isEmpty)
                    Button("批量添加…") { addingTerms = true }
                }
            } header: { Text("专有名词") } footer: { Text("Qwen 和云端识别会参考这些写法。使用云端识别或 AI 时，词表会随请求一起发送。").foregroundStyle(.secondary) }
            Section {
                ForEach(store.config.corrections) { rule in
                    LabeledContent {
                        remove("删除 \(rule.wrong)") { store.config.corrections.removeAll { $0.id == rule.id } }
                    } label: { Text("\(rule.wrong) → \(rule.right)") }
                }
                HStack {
                    TextField("错误写法", text: $wrong, prompt: Text("错误写法，例如 Superbase").foregroundStyle(.secondary)).labelsHidden()
                    Image(systemName: "arrow.right").foregroundStyle(.secondary)
                    TextField("正确写法", text: $right, prompt: Text("正确写法，例如 Supabase").foregroundStyle(.secondary)).labelsHidden().onSubmit(addCorrection)
                    Button("添加", action: addCorrection).disabled(draft.problem(in: nil, config: store.config) != nil)
                }
            } header: { Text("固定替换") } footer: {
                if !wrong.isEmpty, !right.isEmpty, let problem = draft.problem(in: nil, config: store.config) {
                    Text(problem).foregroundStyle(.orange)
                } else {
                    Text("识别后在本机替换。若使用云端 AI 整理，替换后的正文会发送给该服务。").foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("清空所有自动学习的词和进度？", isPresented: $clearingMemory, titleVisibility: .visible) {
            Button("清空学习记录", role: .destructive) {
                store.config.correctionMemory = CorrectionMemory(enabled: store.config.correctionMemory.enabled)
            }
        } message: { Text("专有名词和手动添加的固定替换会保留。") }
        .sheet(isPresented: $addingTerms) { TermImportView(store: store) }
    }

    private func remove(_ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: "minus.circle") }.buttonStyle(.plain).foregroundStyle(.secondary).accessibilityLabel(label)
    }

    private func addTerm() {
        store.config.addTerms(term)
        term = ""
    }

    private func addCorrection() {
        guard draft.problem(in: nil, config: store.config) == nil else { return }
        draft.save(in: nil, to: &store.config)
        wrong = ""; right = ""
    }
}

struct TermImportView: View {
    @ObservedObject var store: Store
    @State var lines = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let count = store.config.newTerms(lines).count
        VStack(alignment: .leading, spacing: 14) {
            Text("批量添加专有名词").font(.headline)
            Text("每行一个词或短语。跳过空行，重复项保留最先添加的大小写。")
            TextEditor(text: $lines)
                .font(.body).autocorrectionDisabled().accessibilityLabel("专有名词，每行一个")
                .border(.separator)
            Text("使用云端识别或 AI 时，词表会随请求一起发送。请只添加常用且可以分享的词。")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Text("新增 \(count) 项").foregroundStyle(.secondary)
                Spacer()
                Button("取消") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("添加") {
                    store.config.addTerms(lines)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction).disabled(count == 0)
            }
        }
        .padding(20)
        .frame(width: 480, height: 360)
    }
}

// MARK: History

private struct HistoryPage: View {
    @ObservedObject var controller: Controller
    @ObservedObject var store: Store
    @ObservedObject var history: History
    @State private var search = ""
    @State private var entries: [HistoryEntry] = []
    @State private var opened: UUID?
    @State private var correcting: HistoryEntry?
    @State private var clearing = false

    var body: some View {
        VStack(spacing: 0) {
            List(entries) { entry in
                VStack(alignment: .leading, spacing: 5) {
                    Text(entry.final.isEmpty ? entry.problem : entry.final)
                        .lineLimit(opened == entry.id ? nil : 2).textSelection(.enabled)
                        .foregroundStyle(entry.final.isEmpty ? .secondary : .primary)
                    if opened == entry.id {
                        if entry.raw != entry.final, !entry.raw.isEmpty { Text("原文：\(entry.raw)").foregroundStyle(.secondary).textSelection(.enabled) }
                        if !entry.problem.isEmpty, !entry.final.isEmpty { Label(entry.problem, systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    }
                    HStack(spacing: 10) {
                        if !entry.problem.isEmpty, !entry.final.isEmpty {
                            Image(systemName: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange).help(entry.problem).accessibilityLabel(entry.problem)
                        }
                        Text(details(entry)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                        if !entry.audioPath.isEmpty { Button("重新识别") { controller.retry(entry) }.disabled(controller.phase.isBusy) }
                        if entry.seconds > 0, !entry.raw.isEmpty {
                            Button("纠正") { correcting = entry }.help("选出识别有误的词，记住正确写法")
                        }
                        if !entry.final.isEmpty { Button("复制") { controller.copy(entry.final) } }
                    }
                    .buttonStyle(.borderless)
                }
                .padding(.vertical, 4).contentShape(Rectangle())
                .onTapGesture { opened = opened == entry.id ? nil : entry.id }
                .contextMenu { Button("删除", role: .destructive) { remove(entry) } }
            }
            .overlay { if entries.isEmpty { ContentUnavailableView(search.isEmpty ? "还没有记录" : "没有找到", systemImage: "clock") } }
            Divider()
            HStack {
                Picker("保留", selection: $store.config.historyDays) { Text("7 天").tag(7); Text("30 天").tag(30); Text("一年").tag(365); Text("一直").tag(0) }.fixedSize()
                Spacer()
                Button("全部删除", role: .destructive) { clearing = true }.disabled(entries.isEmpty)
            }
            .padding(12)
        }
        .searchable(text: $search, prompt: "搜索")
        .onAppear(perform: load)
        .onChange(of: search) { load() }
        .onChange(of: history.revision) { load() }
        .sheet(item: $correcting) { CorrectionEditor(text: $0.raw, store: store) }
        .confirmationDialog("删除全部历史和保留的录音？", isPresented: $clearing) {
            Button("全部删除", role: .destructive) { controller.recorder.discardAllRecoveryRecordings(); history.deleteAll() }
        } message: { Text("删除后无法恢复。概览里的录音时长和次数会保留。") }
    }

    private func load() { entries = history.entries(matching: search) }

    private func remove(_ entry: HistoryEntry) {
        if !entry.audioPath.isEmpty { controller.recorder.discardRecoveryRecording(at: URL(fileURLWithPath: entry.audioPath)) }
        history.delete(entry.id)
    }

    private func details(_ e: HistoryEntry) -> String {
        var parts = [e.date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: Locale(identifier: "zh_CN")))]
        if !e.app.isEmpty { parts.append(e.app) }
        if !e.action.isEmpty { parts.append(e.action) }
        if e.seconds > 0 { parts.append(String(format: "%.0f 秒录音", e.seconds)) }
        if e.speechMs > 0 { parts.append(String(format: "识别 %.1f 秒", Double(e.speechMs) / 1000)) }
        if e.aiMs > 0 { parts.append(String(format: "AI %.1f 秒", Double(e.aiMs) / 1000)) }
        return parts.joined(separator: " · ")
    }
}
