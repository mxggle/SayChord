import XCTest
@testable import Lite

/// Answers after a delay with a fixed text, or with an error.
private final class SlowStub: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var status = 200
    nonisolated(unsafe) static var delay = 0.0
    nonisolated(unsafe) static var count = 0

    override class func canInit(with request: URLRequest) -> Bool {
        request.url?.path.hasSuffix("chat/completions") == true || request.url?.path.hasSuffix("audio/transcriptions") == true
    }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    private var pending: DispatchWorkItem?
    override func stopLoading() { pending?.cancel(); pending = nil }
    override func startLoading() {
        Self.count += 1
        let status = Self.status
        let audio = request.url?.path.hasSuffix("audio/transcriptions") == true
        let reply = audio ? #"{"text":"用 Superbase 只做 2 件事。"}"# : #"{"choices":[{"message":{"content":"整理后"}}]}"#
        let job = DispatchWorkItem { [weak self] in
            guard let self else { return }
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(reply.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
        pending = job
        DispatchQueue.global().asyncAfter(deadline: .now() + Self.delay, execute: job)
    }
}

@MainActor
final class ControllerTests: XCTestCase {
    private var folder: URL!
    private var controller: Controller!
    private var previews: [String] = []

    override func setUp() async throws {
        URLProtocol.registerClass(SlowStub.self)
        SlowStub.status = 200
        SlowStub.delay = 0
        SlowStub.count = 0
        previews = []
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let store = Store(directory: folder)
        let service = AIService(kind: .ollama)
        store.config.services = [service]
        store.config.defaultModel = ModelChoice(serviceID: service.id, model: "m")
        controller = Controller(store: store, history: History(directory: folder), library: ModelLibrary(directory: folder))
        controller.showPreview = { [unowned self] in previews.append($1) }
    }

    override func tearDown() async throws {
        URLProtocol.unregisterClass(SlowStub.self)
        controller = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private var action: Action { Action(name: "测试", icon: "star", prompt: "p", output: .preview) }

    private func waitUntilIdle() async {
        for _ in 0..<200 where controller.phase.isBusy { try? await Task.sleep(for: .milliseconds(10)) }
    }

    /// process() starts its work in a task, so give it a moment to become busy.
    private func start(_ text: String, _ action: Action) async {
        controller.process(text, with: action)
        for _ in 0..<50 where !controller.phase.isBusy && previews.isEmpty { try? await Task.sleep(for: .milliseconds(5)) }
    }

    func testOverlayKeepsOneCapsulePerDictationAndReplacesVisibleResultOnRestart() {
        let overlay = OverlayModel(controller: controller)
        overlay.show(.preparing)
        overlay.isShown = true
        let first = overlay.capsuleID
        for phase in [Controller.Phase.recording(since: Date()), .stopping(at: Date()), .transcribing, .written] {
            overlay.show(phase)
            XCTAssertEqual(overlay.capsuleID, first)
        }
        overlay.show(.preparing)
        XCTAssertNotEqual(overlay.capsuleID, first)
        XCTAssertEqual(overlay.length, "")
        let second = overlay.capsuleID
        overlay.show(.notice("已取消"))
        overlay.isShown = false
        overlay.show(.preparing)
        XCTAssertNotEqual(overlay.capsuleID, second, "An outgoing notice may still be fading away")
    }

    func testStopFreezesElapsedTimeAndReplacesTheMeterThroughoutWork() {
        let overlay = OverlayModel(controller: controller)
        let start = Date(timeIntervalSinceReferenceDate: 500)
        overlay.show(.preparing)
        overlay.show(.recording(since: start))
        XCTAssertNil(overlay.progressAccessibilityLabel)
        overlay.show(.stopping(at: start.addingTimeInterval(69.99)))
        XCTAssertEqual(overlay.length, "1:09")
        XCTAssertEqual(overlay.progressAccessibilityLabel, "转写中")
        overlay.show(.transcribing)
        XCTAssertEqual(overlay.progressAccessibilityLabel, "转写中")
        overlay.isLoading = true
        XCTAssertEqual(overlay.progressAccessibilityLabel, "载入中")
        overlay.show(.processing)
        XCTAssertEqual(overlay.progressAccessibilityLabel, "处理中")
        XCTAssertEqual(overlay.length, "1:09")
        overlay.show(.written)
        XCTAssertNil(overlay.progressAccessibilityLabel)
        overlay.show(.preparing)
        XCTAssertEqual(overlay.length, "")
        overlay.show(.stopping(at: Date()))
        XCTAssertEqual(overlay.length, "0:00")
        XCTAssertNotNil(overlay.progressAccessibilityLabel)
    }

    func testStopIsImmediateEvenDuringStartupAndRepeatedPressesAreIgnored() async throws {
        let service = try XCTUnwrap(controller.store.config.services.first)
        controller.store.config.speech = .cloud(ModelChoice(serviceID: service.id, model: "test-asr"))
        controller.store.config.playsSounds = false
        controller.recorder.hasMicrophonePermissionOverride = true
        controller.recorder.inputAvailabilityOverride = { _ in true }
        controller.recorder.startRecordingOverride = {}
        controller.recorder.stopRecordingOverride = { _ in [] }
        for stopWhileStarting in [true, false] {
            controller.toggleDictation()
            XCTAssertEqual(controller.phase, .preparing)
            if !stopWhileStarting {
                for _ in 0..<200 where controller.phase == .preparing { try await Task.sleep(for: .milliseconds(10)) }
                guard case .recording = controller.phase else { return XCTFail("Expected recording") }
            }
            controller.toggleDictation()
            let stopped = controller.phase
            guard case .stopping = stopped else { return XCTFail("Stop must publish before yielding") }
            XCTAssertTrue(stopped.isBusy)
            controller.toggleDictation()
            XCTAssertEqual(controller.phase, stopped)
            await waitUntilIdle()
            XCTAssertEqual(controller.phase, .notice("录音太短"))
        }
    }

    func testResultIsShownAndSaved() async {
        await start("原文", action)
        await waitUntilIdle()
        XCTAssertEqual(previews, ["整理后"])
        XCTAssertEqual(controller.history.latest?.raw, "原文")
        XCTAssertEqual(controller.history.latest?.final, "整理后")
        XCTAssertEqual(controller.store.config.model(for: action)?.service.isLocal, true, "a local service is not a cloud service")
    }

    func testAutomaticCleanupSkipsClearDictationBeforeCallingAI() async throws {
        let service = try XCTUnwrap(controller.store.config.services.first)
        controller.store.config.speech = .cloud(ModelChoice(serviceID: service.id, model: "test-asr"))
        let openAI = AIService(kind: .openAI)
        controller.store.config.services.append(openAI)
        controller.store.config.actions[0].model = ModelChoice(serviceID: openAI.id, model: "gpt-6-luna")
        controller.store.config.actions[0].output = .preview
        controller.store.config.cleansDictation = true
        controller.store.config.playsSounds = false
        controller.recorder.hasMicrophonePermissionOverride = true
        controller.recorder.inputAvailabilityOverride = { _ in true }
        controller.recorder.startRecordingOverride = {}
        controller.recorder.stopRecordingOverride = { _ in Array(repeating: 0.1, count: 16_000) }
        controller.toggleDictation()
        controller.toggleDictation()
        await waitUntilIdle()
        XCTAssertEqual(SlowStub.count, 1)
        XCTAssertEqual(previews, ["用 Superbase 只做 2 件事。"])
        XCTAssertEqual(controller.history.latest?.aiMs, 0)
        XCTAssertEqual(controller.history.latest?.action, "")
    }

    func testQuickCleanupDeadlineCancelsSlowResponse() async throws {
        SlowStub.delay = 0.7
        let client = AIClient(AIService(kind: .openAI), key: "test-key")
        let began = ContinuousClock.now
        do {
            _ = try await QuickCleanup.complete(client, text: "嗯，周一。", terms: [], budget: .milliseconds(60))
            XCTFail("Missed deadline")
        } catch is QuickCleanup.TimedOut {
            XCTAssertLessThan(ContinuousClock.now - began, .milliseconds(500))
        }
    }

    func testUnsafeCleanupFallsBackToLocallyCorrectedDictation() async throws {
        let service = try XCTUnwrap(controller.store.config.services.first)
        controller.store.config.speech = .cloud(ModelChoice(serviceID: service.id, model: "test-asr"))
        let draft = CorrectionDraft(wrong: "Superbase", right: "Supabase", includeTerm: false)
        draft.save(in: "用 Superbase 只做 2 件事。", to: &controller.store.config)
        var cleanup = Action.presets[0]
        cleanup.output = .preview
        await controller.dictate(Array(repeating: 0.1, count: 16_000), with: cleanup)
        XCTAssertEqual(SlowStub.count, 2)
        XCTAssertEqual(previews, ["用 Supabase 只做 2 件事。"])
        let entry = try XCTUnwrap(controller.history.latest)
        XCTAssertEqual(entry.raw, entry.final)
        XCTAssertTrue(entry.problem.contains("数字"))
        XCTAssertTrue(controller.store.config.terms.isEmpty)
    }

    func testUnsafeCleanupDoesNotReplaceExistingText() async {
        var cleanup = Action.presets[0]
        cleanup.output = .preview
        await start("暂不发布", cleanup)
        await waitUntilIdle()
        XCTAssertTrue(previews.isEmpty)
        guard case .failed = controller.phase else { return XCTFail("\(controller.phase)") }
    }

    func testFailureLeavesTheSelectedTextAlone() async {
        SlowStub.status = 500
        await start("原文", action)
        await waitUntilIdle()
        XCTAssertEqual(previews, [])
        guard case .failed = controller.phase else { return XCTFail("\(controller.phase)") }
    }

    func testCancelDropsALateAnswer() async {
        SlowStub.delay = 0.3
        await start("原文", action)
        XCTAssertTrue(controller.phase.isBusy)
        controller.cancel()
        XCTAssertFalse(controller.phase.isBusy)
        try? await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(previews, [])
        XCTAssertNil(controller.history.latest)
    }

    func testSecondRequestIsIgnoredWhileTheFirstRuns() async {
        SlowStub.delay = 0.2
        await start("一", action)
        controller.process("二", with: action)
        await waitUntilIdle()
        XCTAssertEqual(SlowStub.count, 1)
        XCTAssertEqual(controller.history.latest?.raw, "一")
    }

    func testDisabledServiceSendsNothing() async {
        controller.store.config.services[0].enabled = false
        controller.process("原文", with: action)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(SlowStub.count, 0)
        guard case .failed = controller.phase else { return XCTFail("\(controller.phase)") }
    }

    func testDeletedServiceDoesNotFallBackToTheDefault() async {
        var pinned = action
        pinned.model = ModelChoice(serviceID: UUID(), model: "m")
        controller.process("原文", with: pinned)
        try? await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(SlowStub.count, 0)
    }

    private func addModel(_ name: String) throws {
        let model = folder.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: model, withIntermediateDirectories: true)
        for file in ["config.json", "tokenizer.json", "model.safetensors"] { try Data("{}".utf8).write(to: model.appendingPathComponent(file)) }
        controller.library.refresh()
    }

    func testFirstModelIsSelectedAndALaterOneIsNot() throws {
        XCTAssertNil(controller.store.config.speech)
        try addModel("first")
        XCTAssertEqual(controller.store.config.speech, .qwen(folder: "first"))
        try addModel("second")
        XCTAssertEqual(controller.store.config.speech, .qwen(folder: "first"))
    }
}
