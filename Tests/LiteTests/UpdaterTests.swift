import CryptoKit
import XCTest
@testable import Lite

/// Plays GitHub: the release list, then the file, which GitHub hands over to another server.
private final class GitHubStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var release = ""
    nonisolated(unsafe) static var file = Data()
    nonisolated(unsafe) static var seen: [URLRequest] = []

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!
        Self.seen.append(request)
        if url.path.contains("/assets/") {
            let moved = HTTPURLResponse(url: url, statusCode: 302, httpVersion: nil, headerFields: ["Location": "https://files.test/app.zip"])!
            // The system copies the headers on some versions, so the test does as well.
            var next = request
            next.url = URL(string: "https://files.test/app.zip")!
            client?.urlProtocol(self, wasRedirectedTo: next, redirectResponse: moved)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let body = url.host() == "files.test" ? Self.file : Data(Self.release.utf8)
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: url, statusCode: Self.status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

@MainActor
final class UpdaterTests: XCTestCase {
    nonisolated private static let certificate = ProcessInfo.processInfo.environment["TEST_SIGN_IDENTITY"] ?? "SayChord Local Signing"
    private var folder: URL!
    private var app: URL { folder.appendingPathComponent("Applications/Lite.app") }

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        GitHubStub.status = 200
        GitHubStub.release = ""
        GitHubStub.file = Data()
        GitHubStub.seen = []
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder) }

    private func updater(version: String = "0.1.0") -> Updater {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [GitHubStub.self]
        return Updater(app: app, version: version, session: URLSession(configuration: configuration))
    }

    @discardableResult
    private func run(_ tool: String, _ arguments: String...) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
    }

    private func makeApp(at url: URL, version: String, identity: String = certificate, identifier: String = "test.lite") throws {
        try FileManager.default.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/usr/bin/true"), to: url.appendingPathComponent("Contents/MacOS/Lite"))
        let info: NSDictionary = ["CFBundleIdentifier": identifier, "CFBundleExecutable": "Lite", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version]
        try info.write(to: url.appendingPathComponent("Contents/Info.plist"))
        guard try run("/usr/bin/codesign", "--force", "--sign", identity, url.path) == 0 else { throw XCTSkip("the signing certificate is not on this Mac") }
    }

    private func publish(_ version: String, contains inside: String? = nil, identity: String = certificate, identifier: String = "test.lite", digest: String? = nil) throws {
        let new = folder.appendingPathComponent("release/Lite.app"), zip = folder.appendingPathComponent("Lite.zip")
        try makeApp(at: new, version: inside ?? version, identity: identity, identifier: identifier)
        try run("/usr/bin/ditto", "-c", "-k", "--keepParent", new.path, zip.path)
        GitHubStub.file = try Data(contentsOf: zip)
        let sum = digest ?? SHA256.hash(data: GitHubStub.file).map { String(format: "%02x", $0) }.joined()
        GitHubStub.release = #"{"tag_name":"v\#(version)","body":"notes","assets":[{"name":"Lite.zip","url":"https://api.github.com/repos/x/y/releases/assets/1","digest":"sha256:\#(sum)"}]}"#
    }

    private var installed: String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }

    private func update(_ updater: Updater) async {
        await updater.check()
        if let release = updater.available { await updater.install(release, relaunch: false) }
    }

    private func reason(_ updater: Updater) -> String { if case .failed(let reason) = updater.state { reason } else { "" } }

    func testVersionsAreComparedAsNumbers() {
        XCTAssertTrue(Updater.isNewer("0.10.0", than: "0.9.1"))
        XCTAssertFalse(Updater.isNewer("0.9.1", than: "0.9.1"))
        XCTAssertFalse(Updater.isNewer("0.2.0", than: "0.10.0"))
    }

    func testPublicUpdateIsAnonymousIncludingRedirects() async throws {
        try makeApp(at: app, version: "0.1.0")
        try publish("0.2.0")
        let updater = updater()
        await update(updater)
        XCTAssertEqual(reason(updater), "")
        XCTAssertEqual(installed, "0.2.0")
        XCTAssertEqual(try run("/usr/bin/codesign", "--verify", "--strict", app.path), 0)
        for request in GitHubStub.seen {
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
        }
        XCTAssertTrue(GitHubStub.seen.contains { $0.url?.host() == "files.test" })
    }

    func testSameVersionIsUpToDate() async {
        GitHubStub.release = #"{"tag_name":"v0.1.0","body":null,"assets":[{"name":"a.zip","url":"https://api.github.com/1"}]}"#
        let updater = updater()
        await updater.check()
        XCTAssertEqual(updater.state, .upToDate)
    }

    func testOtherSignatureIsRefused() async throws {
        try makeApp(at: app, version: "0.1.0")
        try publish("0.2.0", identity: "-")
        let updater = updater()
        await update(updater)
        XCTAssertTrue(reason(updater).contains("签名"), reason(updater))
        XCTAssertEqual(installed, "0.1.0")
    }

    func testOtherAppWithTheSameCertificateIsRefused() async throws {
        try makeApp(at: app, version: "0.1.0")
        try publish("0.2.0", identifier: "test.other")
        let updater = updater()
        await update(updater)
        XCTAssertTrue(reason(updater).contains("签名"), reason(updater))
        XCTAssertEqual(installed, "0.1.0")
    }

    func testOlderAppUnderANewerNumberIsRefused() async throws {
        try makeApp(at: app, version: "0.1.0")
        try publish("0.2.0", contains: "0.0.9")
        let updater = updater()
        await update(updater)
        XCTAssertTrue(reason(updater).contains("版本号"), reason(updater))
        XCTAssertEqual(installed, "0.1.0")
    }

    func testDamagedDownloadIsRefused() async throws {
        try makeApp(at: app, version: "0.1.0")
        try publish("0.2.0", digest: String(repeating: "0", count: 64))
        let updater = updater()
        await update(updater)
        XCTAssertTrue(reason(updater).contains("不完整"), reason(updater))
        XCTAssertEqual(installed, "0.1.0")
    }

    func testPublicReleaseCheckNeedsNoCredentials() async {
        GitHubStub.status = 404
        let client = updater()
        await client.check()
        XCTAssertEqual(GitHubStub.seen.first?.url?.absoluteString, "https://api.github.com/repos/mxggle/SayChord/releases/latest")
        XCTAssertNil(GitHubStub.seen.first?.value(forHTTPHeaderField: "Authorization"))
        XCTAssertTrue(reason(client).contains("公开版本"))
        GitHubStub.status = 429
        await client.check()
        XCTAssertTrue(reason(client).contains("稍后重试"))
    }

    func testMissingDigestIsRejected() async throws {
        try FileManager.default.createDirectory(at: app.deletingLastPathComponent(), withIntermediateDirectories: true)
        GitHubStub.file = Data("unverified".utf8)
        GitHubStub.release = #"{"tag_name":"v1.0","assets":[{"name":"SayChord.zip","url":"https://api.github.com/repos/x/y/releases/assets/1"}]}"#
        let client = updater()
        await update(client)
        XCTAssertTrue(reason(client).contains("校验信息"), reason(client))
    }

    func testFailedDailyCheckStaysSilent() async {
        GitHubStub.status = 500
        let updater = updater()
        await updater.check(quietly: true)
        XCTAssertEqual(updater.state, .idle)
    }
}
