import AppKit
import Combine

/// Only the regular app attaches this service. Dictation never waits for iCloud.
@MainActor
final class UsageSync: ObservableObject {
    @Published private(set) var enabled = false
    @Published private(set) var snapshots: [UsageSnapshot] = []
    @Published private(set) var status = "仅显示本机统计"
    private static let preference = "overview.iCloudAccount.v1"
    private let drive = UsageDrive()
    private weak var controller: Controller?
    private var observers = Set<AnyCancellable>()
    private var task: Task<Void, Never>?

    func start(_ controller: Controller) {
        let environment = ProcessInfo.processInfo.environment
        guard environment["LITE_BENCH"] == nil, environment["LITE_DATA_DIR"] == nil,
              environment["XCTestConfigurationFilePath"] == nil else { return }
        self.controller = controller
        if UserDefaults.standard.data(forKey: Self.preference) != nil { connect() }
    }

    func setEnabled(_ value: Bool) {
        if !value {
            task?.cancel()
            task = nil
            observers.removeAll()
            UserDefaults.standard.removeObject(forKey: Self.preference)
            enabled = false
            snapshots = []
            status = "仅显示本机统计，云端已有数据会保留"
            return
        }
        guard controller != nil, !enabled else { return }
        guard let account = UsageDrive.account() else {
            status = "请先登录 iCloud 并开启 iCloud 云盘"
            return
        }
        UserDefaults.standard.set(account, forKey: Self.preference)
        connect()
    }

    private func connect() {
        guard let controller else { return }
        enabled = true
        controller.history.$revision.dropFirst()
            .debounce(for: .seconds(5), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &observers)
        NotificationCenter.default.publisher(for: .NSUbiquityIdentityDidChange)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in
                self?.snapshots = []
                self?.refresh()
            }.store(in: &observers)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.refresh() }.store(in: &observers)
        refresh()
    }

    func refresh() {
        guard enabled, let controller, let account = UserDefaults.standard.data(forKey: Self.preference) else { return }
        task?.cancel()
        task = Task(priority: .utility) { [weak self, weak controller] in
            var delay = 3
            while !Task.isCancelled {
                guard let self, let controller else { return }
                while controller.phase.isBusy {
                    do { try await Task.sleep(for: .seconds(3)) } catch { return }
                }
                guard let source = controller.history.usageSource() else {
                    status = "无法读取本机统计，请稍后重试"
                    return
                }
                do {
                    let result = try await drive.sync(database: controller.history.databaseURL, source: source, account: account)
                    try Task.checkCancellation()
                    let available = Set(result.snapshots.map(\.source))
                    let previous = result.pending ? snapshots.filter { !available.contains($0.source) } : []
                    let updated = (previous + result.snapshots).sorted { $0.source.uuidString < $1.source.uuidString }
                    if snapshots != updated { snapshots = updated }
                    if !result.pending {
                        if available.contains(source) {
                            status = "已上传 · 汇总 \(available.count) 台 Mac 的统计"
                        } else {
                            status = available.isEmpty ? "已连接，等待首次录音" : "已读取 \(available.count) 台 Mac 的统计"
                        }
                        return
                    }
                    status = "等待 iCloud 上传或下载"
                } catch {
                    guard !Task.isCancelled else { return }
                    switch error {
                    case UsageDrive.Issue.changedAccount:
                        setEnabled(false)
                        status = "iCloud 账户已更换，如需同步请重新开启"
                        return
                    case UsageDrive.Issue.notDownloaded: status = "等待 iCloud 下载"
                    case UsageDrive.Issue.unsafeItem:
                        status = "同步已暂停，请检查统计目录是否为私有文件夹"
                        return
                    case UsageDrive.Issue.conflict, UsageDrive.Issue.invalidData, is DecodingError:
                        status = "统计文件冲突或格式异常，已暂停同步"
                        return
                    default: status = "同步暂不可用，本机统计已保留，稍后自动重试"
                    }
                }
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                delay = min(delay * 3, 300)
            }
        }
        status = "正在同步…"
    }
}
