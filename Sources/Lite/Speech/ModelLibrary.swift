import Foundation

/// Qwen3-ASR models on this Mac: which ones exist, download, import from TypeWhisper, delete.
@MainActor
final class ModelLibrary: ObservableObject {
    struct Known: Identifiable {
        let repo: String
        let title: String
        let size: String
        var id: String { folder }
        var folder: String { repo.components(separatedBy: "/").last! }
    }

    static let known = [
        Known(repo: "mlx-community/Qwen3-ASR-1.7B-8bit", title: "Qwen3 1.7B 8-bit", size: "2.5 GB"),
        Known(repo: "mlx-community/Qwen3-ASR-1.7B-6bit", title: "Qwen3 1.7B 6-bit", size: "2.0 GB"),
        Known(repo: "mlx-community/Qwen3-ASR-0.6B-6bit", title: "Qwen3 0.6B 6-bit", size: "0.9 GB"),
    ]

    @Published private(set) var installed: Set<String> = []
    /// 0…1 while a model downloads, by folder.
    @Published private(set) var progress: [String: Double] = [:]
    @Published var problem: String?
    private var tasks: [String: Task<Void, Never>] = [:]
    let directory: URL

    init(directory: URL = AppConstants.appSupportDirectory.appendingPathComponent("Models", isDirectory: true)) {
        self.directory = directory
        refresh()
    }

    func url(_ folder: String) -> URL { directory.appendingPathComponent(folder, isDirectory: true) }

    func refresh() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        installed = Set(names.filter { !$0.hasSuffix(".partial") && Self.isComplete(url($0)) })
    }

    nonisolated static func isComplete(_ folder: URL) -> Bool {
        let names = Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
        guard names.contains("config.json"), names.contains(where: { $0.hasSuffix(".safetensors") }),
              names.contains("tokenizer.json") || (names.contains("vocab.json") && names.contains("merges.txt")) else { return false }
        // A split model lists its parts; every one must be there.
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("model.safetensors.index.json")),
              let map = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["weight_map"] as? [String: String] else { return true }
        return Set(map.values).isSubset(of: names)
    }

    // MARK: Import

    struct Found: Identifiable, Hashable {
        let folder: String
        let source: URL
        var id: String { folder }
    }

    /// Models TypeWhisper already downloaded and Lite does not have yet.
    func importable() -> [Found] {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let apps = ((try? FileManager.default.contentsOfDirectory(atPath: support.path)) ?? [])
            .filter { $0.hasPrefix("TypeWhisper") && $0 != AppConstants.appSupportDirectory.lastPathComponent }
        var found: [Found] = []
        for app in apps {
            let models = support.appendingPathComponent("\(app)/PluginData/com.typewhisper.qwen3/models")
            for repo in (try? FileManager.default.contentsOfDirectory(atPath: models.path)) ?? [] where repo.hasPrefix("models--") {
                let folder = repo.components(separatedBy: "--").last!
                let snapshots = models.appendingPathComponent("\(repo)/snapshots")
                for snapshot in (try? FileManager.default.contentsOfDirectory(atPath: snapshots.path)) ?? [] {
                    let source = snapshots.appendingPathComponent(snapshot)
                    if Self.isComplete(source), !installed.contains(folder), !found.contains(where: { $0.folder == folder }) {
                        found.append(Found(folder: folder, source: source))
                    }
                }
            }
        }
        return found
    }

    /// Copies as an APFS clone: no extra disk space, and TypeWhisper's own files stay untouched.
    func importModel(_ found: Found) async throws {
        let target = url(found.folder), partial = url(found.folder + ".partial")
        try await Task.detached {
            let fm = FileManager.default
            try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? fm.removeItem(at: partial)
            try fm.createDirectory(at: partial, withIntermediateDirectories: true)
            for name in try fm.contentsOfDirectory(atPath: found.source.path) {
                // Snapshot entries can be links into a shared blob folder; clone the real file.
                try fm.copyItem(at: found.source.appendingPathComponent(name).resolvingSymlinksInPath(), to: partial.appendingPathComponent(name))
            }
            try fm.moveItem(at: partial, to: target)
        }.value
        refresh()
    }

    // MARK: Download

    func download(_ model: Known) {
        guard tasks[model.folder] == nil else { return }
        problem = nil
        progress[model.folder] = 0
        tasks[model.folder] = Task {
            do {
                try await fetch(model)
            } catch is CancellationError {
            } catch let error as URLError where error.code == .cancelled {
            } catch {
                problem = "下载 \(model.title) 失败：\(error.localizedDescription)。再点一次会接着下载。"
            }
            tasks[model.folder] = nil
            progress[model.folder] = nil
            refresh()
        }
    }

    func cancelDownload(_ folder: String) { tasks[folder]?.cancel() }

    private struct RemoteFile: Decodable { let path: String; let size: Int64; let type: String }

    /// Finished files stay in the .partial folder, so a retry only fetches the missing ones.
    private func fetch(_ model: Known) async throws {
        let partial = url(model.folder + ".partial")
        try FileManager.default.createDirectory(at: partial, withIntermediateDirectories: true)
        let list = URL(string: "https://huggingface.co/api/models/\(model.repo)/tree/main")!
        let (data, response) = try await URLSession.shared.data(from: list)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw AIError(message: "找不到模型文件列表") }
        let files = try JSONDecoder().decode([RemoteFile].self, from: data)
            .filter { $0.type == "file" && ["safetensors", "json", "txt"].contains(($0.path as NSString).pathExtension) }
        let total = files.reduce(0) { $0 + $1.size }
        let free = try partial.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage ?? .max
        guard free > total + 500_000_000 else { throw AIError(message: "磁盘空间不足") }

        var done: Int64 = 0
        for file in files {
            let target = partial.appendingPathComponent(file.path)
            let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int64) ?? nil
            if size != file.size {
                try? FileManager.default.removeItem(at: target)
                let source = URL(string: "https://huggingface.co/\(model.repo)/resolve/main/\(file.path)")!
                let before = done
                let folder = model.folder
                let watcher = DownloadWatcher { [weak self] received in
                    Task { @MainActor in if self?.progress[folder] != nil { self?.progress[folder] = Double(before + received) / Double(max(total, 1)) } }
                }
                let (temporary, answer) = try await URLSession.shared.download(from: source, delegate: watcher)
                guard (answer as? HTTPURLResponse)?.statusCode == 200 else { throw AIError(message: "\(file.path) 下载失败") }
                let received = (try? FileManager.default.attributesOfItem(atPath: temporary.path)[.size] as? Int64) ?? nil
                guard received == file.size else { throw AIError(message: "\(file.path) 不完整") }
                try FileManager.default.moveItem(at: temporary, to: target)
            }
            done += file.size
            progress[model.folder] = Double(done) / Double(max(total, 1))
            try Task.checkCancellation()
        }
        guard Self.isComplete(partial) else { throw AIError(message: "模型文件不完整") }
        try FileManager.default.moveItem(at: partial, to: url(model.folder))
    }

    /// Moves the files to the Trash, so a wrong click can be undone.
    func delete(_ folder: String) {
        do { try FileManager.default.trashItem(at: url(folder), resultingItemURL: nil) } catch { problem = error.localizedDescription }
        refresh()
    }
}

private final class DownloadWatcher: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let report: @Sendable (Int64) -> Void
    private var observation: NSKeyValueObservation?
    init(report: @escaping @Sendable (Int64) -> Void) { self.report = report }

    func urlSession(_: URLSession, didCreateTask task: URLSessionTask) {
        let report = report
        observation = task.observe(\.countOfBytesReceived) { task, _ in report(task.countOfBytesReceived) }
    }
}
