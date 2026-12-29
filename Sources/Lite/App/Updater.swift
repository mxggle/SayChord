import AppKit
import CryptoKit
import Security

/// Fetch public GitHub releases without accessing any credentials.
@MainActor
final class Updater: ObservableObject {
    nonisolated static let repository = "mxggle/SayChord"

    enum State: Equatable {
        case idle, checking, upToDate, available(Release), installing(Release), failed(String)
    }

    struct Release: Equatable, Sendable {
        let version: String
        let notes: String
        let download: URL
        /// SHA-256 of the file as GitHub received it.
        let digest: String?
    }

    @Published private(set) var state = State.idle
    private let api: URL
    private let app: URL
    private let version: String
    private let session: URLSession
    private var loop: Task<Void, Never>?
    /// The app is not closed in the middle of a dictation.
    var isBusy: () -> Bool = { false }

    init(
        api: URL = URL(string: "https://api.github.com")!, app: URL = Bundle.main.bundleURL, version: String = Updater.currentVersion,
        session: URLSession = URLSession(configuration: .ephemeral)
    ) {
        (self.api, self.app, self.version, self.session) = (api, app, version, session)
    }

    nonisolated static var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    var available: Release? { if case .available(let release) = state { release } else { nil } }

    /// Looks once a day while the app runs. It only tells; nothing is installed without a click.
    func checkDaily() {
        loop?.cancel()
        loop = Task { [weak self] in
            // Not during the launch, and not before the network is up after a login.
            try? await Task.sleep(for: .seconds(30))
            while !Task.isCancelled {
                guard let self else { return }
                if self.available == nil { await self.check(quietly: true) }
                try? await Task.sleep(for: .seconds(86_400), tolerance: .seconds(600))
            }
        }
    }

    func check(quietly: Bool = false) async {
        switch state { case .checking, .installing: return; default: break }
        let before = state
        state = .checking
        do {
            let release = try await latest()
            state = Self.isNewer(release.version, than: version) ? .available(release) : quietly ? .idle : .upToDate
        } catch {
            // A failed daily check is no reason to bother anyone.
            state = quietly ? before : .failed(error.localizedDescription)
        }
    }

    /// Downloads and checks the release, then puts it in place of the running app and starts it again.
    func install(_ release: Release, relaunch: Bool = true) async {
        guard state == .available(release) else { return }
        state = .installing(release)
        do {
            guard !app.path.contains("/AppTranslocation/") else { throw AIError(message: "请先把应用拖到“应用程序”文件夹，再从那里打开并更新") }
            guard FileManager.default.isWritableFile(atPath: app.deletingLastPathComponent().path) else { throw AIError(message: "没有权限替换 \(app.path)") }
            // On the same disk as the app, so the last step is a rename and cannot stop halfway.
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let new = try await fetch(release, into: folder)
            try Self.verify(new, replaces: app, version: release.version)
            _ = try FileManager.default.replaceItemAt(app, withItemAt: new, options: .usingNewMetadataOnly)
            while isBusy() { try await Task.sleep(for: .milliseconds(500)) }
            if relaunch { Self.openAfterQuit(app) }
        } catch {
            state = .failed("更新没有完成，现在的版本不受影响。\(error.localizedDescription)")
        }
    }

    // MARK: GitHub

    private func request(_ url: URL, accept: String) -> URLRequest {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("2022-11-28", forHTTPHeaderField: "X-GitHub-Api-Version")
        return request
    }

    private struct Answer: Decodable {
        struct Asset: Decodable { let name: String, url: URL, digest: String? }
        let tag_name: String, body: String?, assets: [Asset]
    }

    private func latest() async throws -> Release {
        let request = request(api.appendingPathComponent("repos/\(Self.repository)/releases/latest"), accept: "application/vnd.github+json")
        let (data, response) = try await send { try await self.session.data(for: request) }
        try Self.check(response)
        guard let answer = try? JSONDecoder().decode(Answer.self, from: data) else { throw AIError(message: "GitHub 的回应无法读取") }
        guard let asset = answer.assets.first(where: { $0.name.hasSuffix(".zip") }) else { throw AIError(message: "最新版本里没有安装包") }
        let version = answer.tag_name.hasPrefix("v") ? String(answer.tag_name.dropFirst()) : answer.tag_name
        return Release(version: version, notes: answer.body ?? "", download: asset.url, digest: asset.digest)
    }

    private func fetch(_ release: Release, into folder: URL) async throws -> URL {
        // Initial asset URLs must be on the same GitHub API host.
        guard release.download.host() == api.host(), release.download.scheme == api.scheme else { throw AIError(message: "安装包的地址不对") }
        let request = request(release.download, accept: "application/octet-stream")
        let (file, response) = try await send { try await self.session.download(for: request, delegate: HTTPSRedirect()) }
        try Self.check(response)
        let zip = folder.appendingPathComponent("update.zip"), out = folder.appendingPathComponent("new")
        try FileManager.default.moveItem(at: file, to: zip)
        guard let digest = release.digest, digest.hasPrefix("sha256:"),
              try Self.sha256(of: zip) == digest.dropFirst(7)
        else { throw AIError(message: "下载的文件不完整或缺少校验信息，请再试一次") }
        try await Self.run("/usr/bin/ditto", ["-x", "-k", zip.path, out.path])
        let apps = try FileManager.default.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
        guard apps.count == 1 else { throw AIError(message: "安装包里没有找到应用") }
        return apps[0]
    }

    private func send<T>(_ work: () async throws -> T) async throws -> T {
        do { return try await work() } catch let error as URLError {
            throw AIError(message: error.code == .notConnectedToInternet ? "没有联网" : "连不上 GitHub：\(error.localizedDescription)")
        }
    }

    nonisolated private static func check(_ response: URLResponse) throws {
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: return
        case 404: throw AIError(message: "暂时没有可下载的公开版本")
        case 403, 429: throw AIError(message: "GitHub 暂时限制了访问，请稍后重试")
        case let status: throw AIError(message: "GitHub 返回错误 \(status)")
        }
    }

    // MARK: Checks

    nonisolated static func isNewer(_ a: String, than b: String) -> Bool { a.compare(b, options: .numeric) == .orderedDescending }

    /// Only an app with the same identifier, signed with the same certificate, may take the place of this one.
    /// That is also what keeps the microphone and accessibility permissions.
    nonisolated static func verify(_ new: URL, replaces old: URL, version: String) throws {
        var current: SecStaticCode?, candidate: SecStaticCode?, requirement: SecRequirement?, text: CFString?
        guard SecStaticCodeCreateWithPath(old as CFURL, [], &current) == errSecSuccess, let current,
              SecCodeCopyDesignatedRequirement(current, [], &requirement) == errSecSuccess, let requirement,
              SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text = text as String?
        else { throw AIError(message: "读不到当前应用的签名") }
        guard text.contains("certificate leaf") else { throw AIError(message: "当前应用是临时签名，请手动下载新版") }
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        guard SecStaticCodeCreateWithPath(new as CFURL, [], &candidate) == errSecSuccess, let candidate,
              SecStaticCodeCheckValidity(candidate, flags, requirement) == errSecSuccess
        else { throw AIError(message: "新版的签名和当前应用不一致，没有安装") }
        // A signed but older app must not pass for an update.
        let info = NSDictionary(contentsOf: new.appendingPathComponent("Contents/Info.plist"))
        guard info?["CFBundleShortVersionString"] as? String == version else { throw AIError(message: "安装包的版本号不对") }
    }

    nonisolated private static func sha256(of file: URL) throws -> String {
        SHA256.hash(data: try Data(contentsOf: file, options: .mappedIfSafe)).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated private static func run(_ tool: String, _ arguments: [String]) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            process.terminationHandler = { $0.terminationStatus == 0 ? done.resume() : done.resume(throwing: AIError(message: "安装包无法解压")) }
            do { try process.run() } catch { process.terminationHandler = nil; done.resume(throwing: error) }
        }
    }

    /// The new app can only start once this one is gone.
    private static func openAfterQuit(_ app: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.2; done; exec /usr/bin/open \"$2\"", "sh", String(getpid()), app.path]
        try? process.run()
        NSApp.terminate(nil)
    }
}

/// GitHub redirects the asset download to its HTTPS file host.
private final class HTTPSRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_: URLSession, task: URLSessionTask, willPerformHTTPRedirection _: HTTPURLResponse, newRequest request: URLRequest) async -> URLRequest? {
        request.url?.scheme == "https" ? request : nil
    }
}
