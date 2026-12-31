import XCTest
@testable import Lite

/// Answers requests from a queue and records them, so nothing leaves the test.
private final class StubProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var responses: [(status: Int, body: String)] = []
    nonisolated(unsafe) static var requests: [(request: URLRequest, body: [String: Any])] = []
    nonisolated(unsafe) static var payload = Data()
    nonisolated(unsafe) static var failure: URLError.Code?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while true {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        Self.payload = data
        Self.requests.append((request, body))
        if let failure = Self.failure {
            client?.urlProtocol(self, didFailWithError: URLError(failure))
            return
        }
        let next = Self.responses.isEmpty ? (status: 500, body: "{}") : Self.responses.removeFirst()
        let response = HTTPURLResponse(url: request.url!, statusCode: next.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(next.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class AIClientTests: XCTestCase {
    private let openAIAnswer = #"{"choices":[{"message":{"content":"hi"}}]}"#

    override func setUp() {
        StubProtocol.responses = []
        StubProtocol.requests = []
        StubProtocol.payload = Data()
        StubProtocol.failure = nil
    }

    private func client(_ kind: ServiceKind, baseURL: String? = nil) -> AIClient {
        var service = AIService(kind: kind)
        if let baseURL { service.baseURL = baseURL }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubProtocol.self]
        return AIClient(service, key: "test-key", session: URLSession(configuration: configuration))
    }

    private func complete(_ client: AIClient) async throws -> String {
        try await client.complete(model: "m", system: "sys", user: "usr", timeout: 5)
    }

    private func errorMessage(_ client: AIClient) async -> String {
        do {
            _ = try await complete(client)
            return ""
        } catch {
            return error.localizedDescription
        }
    }

    func testOpenAIRequest() async throws {
        StubProtocol.responses = [(200, openAIAnswer)]
        let answer = try await complete(client(.openAI))
        XCTAssertEqual(answer, "hi")
        let sent = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(sent.request.url?.absoluteString, "https://api.openai.com/v1/chat/completions")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "Authorization"), "Bearer test-key")
        XCTAssertEqual(sent.body["model"] as? String, "m")
        XCTAssertEqual(sent.body["reasoning_effort"] as? String, "low")
        XCTAssertNil(sent.body["service_tier"])
        XCTAssertEqual(sent.body["messages"] as? [[String: String]], [["role": "system", "content": "sys"], ["role": "user", "content": "usr"]])
    }

    func testLunaQuickCleanupUsesOneRequestAndNeverRetries() async throws {
        StubProtocol.responses = [(200, openAIAnswer)]
        let answer = try await QuickCleanup.complete(client(.openAI), text: "Um, hi", terms: ["SayChord"])
        XCTAssertEqual(answer, "hi")
        XCTAssertEqual(StubProtocol.requests.count, 1)
        let request = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(request.body["reasoning_effort"] as? String, "none")
        XCTAssertEqual(request.body["model"] as? String, "gpt-6-luna")
        XCTAssertEqual(request.body["service_tier"] as? String, "fast")
        let messages = try XCTUnwrap(request.body["messages"] as? [[String: String]])
        XCTAssertEqual(messages.first?["content"], PromptBuilder.system(Action.presets[0], terms: ["SayChord"]))
        StubProtocol.responses = [(400, #"{"error":{"message":"Unsupported reasoning_effort"}}"#)]
        do {
            _ = try await QuickCleanup.complete(client(.openAI), text: "Um, hi", terms: [])
            XCTFail("Expected failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("reasoning_effort"))
        }
        XCTAssertEqual(StubProtocol.requests.count, 2)
    }

    private func speech(_ api: AIClient, model: String = "gpt-transcribe", language: String? = nil,
                        terms: [String] = [], enabled: Bool = true) async throws -> String {
        var config = Config()
        config.services = [api.service]
        config.speech = .cloud(ModelChoice(serviceID: api.service.id, model: model))
        config.usesVocabularyPack = enabled
        config.terms = terms
        let draft = CorrectionDraft(wrong: "PrivateWrong", right: "PrivateRight", includeTerm: false)
        draft.save(in: "PrivateWrong", to: &config)
        XCTAssertEqual(config.corrections.count, 1)
        let before = StubProtocol.requests.count
        defer {
            XCTAssertEqual(StubProtocol.requests.count, before + 1)
            let body = String(decoding: StubProtocol.payload, as: UTF8.self)
            XCTAssertFalse(body.contains("PrivateWrong"))
            XCTAssertFalse(body.contains("PrivateRight"))
        }
        return try await api.transcribe(wav: Data([0, 1]), model: model, language: language,
                                        vocabulary: .prepare(config), timeout: 5)
    }

    func testCloudSpeechGetsOnlyOptedInHints() async throws {
        var config = Config()
        let api = client(.openAI)
        for sendTerms in [false, true] {
            if sendTerms { config.addTerms("GitHub\n TypeWhisper Lite \nGitHub") }
            StubProtocol.responses = [(200, #"{"text":"heard"}"#)]
            let text = try await speech(api, model: "m", terms: config.terms, enabled: false)
            XCTAssertEqual(text, "heard")
            let body = String(decoding: StubProtocol.payload, as: UTF8.self)
            XCTAssertEqual(body.contains("name=\"prompt\""), sendTerms)
            XCTAssertEqual(body.contains("GitHub, TypeWhisper Lite"), sendTerms)
            XCTAssertFalse(body.contains("name=\"language\""))
            XCTAssertFalse(body.contains("Supabase"))
            XCTAssertFalse(body.contains("Superbase"))
        }
    }

    func testGPTVocabularyUsesOneRequestAndRetainsAutomaticLanguage() async throws {
        StubProtocol.responses = [(200, #"{"text":"Supabase"}"#)]
        let text = try await speech(client(.openAI))
        XCTAssertEqual(text, "Supabase")
        XCTAssertEqual(StubProtocol.requests.first?.request.url?.absoluteString, "https://api.openai.com/v1/audio/transcriptions")
        let body = String(decoding: StubProtocol.payload, as: UTF8.self)
        XCTAssertEqual(body.components(separatedBy: "name=\"keywords[]\"").count - 1, 9)
        for name in VocabularyPack.development.words {
            XCTAssertTrue(body.contains("name=\"keywords[]\"\r\n\r\n\(name)\r\n"))
        }
        XCTAssertFalse(body.contains("name=\"prompt\""))
        XCTAssertFalse(body.contains("name=\"language"))
    }

    func testExplicitLanguageAndPersonalSpellingWin() async throws {
        StubProtocol.responses = [(200, #"{"text":"x"}"#)]
        _ = try await speech(
            client(.openAI, baseURL: "https://api.openai.com/v1/"), language: "ja",
            terms: [" GITHUB ", "gitHub", "Example Office", "<invalid>", "multi\r\nline", "", "bad>"]
        )
        let body = String(decoding: StubProtocol.payload, as: UTF8.self)
        XCTAssertTrue(body.contains("name=\"languages[]\"\r\n\r\nja\r\n"))
        XCTAssertFalse(body.contains("name=\"language\""))
        XCTAssertTrue(body.contains("name=\"keywords[]\"\r\n\r\nGITHUB\r\n"))
        XCTAssertTrue(body.contains("name=\"keywords[]\"\r\n\r\nExample Office\r\n"))
        XCTAssertEqual(body.components(separatedBy: "name=\"keywords[]\"").count - 1, 10)
        for value in ["gitHub", "GitHub", "invalid", "multi\r\nline", "bad>"] { XCTAssertFalse(body.contains(value)) }
        let bulk = VocabularyPack.development.keywords(terms: [String(repeating: "X", count: 81)] + (0..<300).map(String.init))
        XCTAssertEqual(bulk, (0..<64).map(String.init))
    }

    func testOnlyNativeGPTUsesKeywordFieldsAndOtherModelsGetOnePrompt() async throws {
        for (api, model, enabled) in [
            (client(.openAI), "gpt-transcribe", false),
            (client(.openAI), "gpt-4o-transcribe", true),
            (client(.openAI, baseURL: "https://api.openai.com/v1/proxy"), "gpt-transcribe", true),
            (client(.custom, baseURL: "https://api.openai.com/v1"), "gpt-transcribe", true),
            (client(.groq), "whisper-large-v3", true),
            (client(.groq), "whisper-large-v3", false),
        ] {
            StubProtocol.responses = [(200, #"{"text":"x"}"#)]
            _ = try await speech(api, model: model, language: "ja", terms: ["a", "b"], enabled: enabled)
            let body = String(decoding: StubProtocol.payload, as: UTF8.self)
            let words = ["a", "b"] + (enabled ? VocabularyPack.development.words : [])
            XCTAssertTrue(body.contains("name=\"language\"\r\n\r\nja\r\n"))
            XCTAssertEqual(body.components(separatedBy: "name=\"prompt\"").count, 2)
            XCTAssertTrue(body.contains("name=\"prompt\"\r\n\r\n\(words.joined(separator: ", "))\r\n"))
            XCTAssertFalse(body.contains("keywords[]"))
            XCTAssertFalse(body.contains("languages[]"))
            XCTAssertEqual(body.contains("Supabase"), enabled)
        }
    }

    func testGeminiKeepsHintsWithTheAudioInOneRequest() async throws {
        for enabled in [true, false] {
            StubProtocol.responses = [(200, #"{"candidates":[{"content":{"parts":[{"text":"heard"}]}}]}"#)]
            let text = try await speech(client(.gemini), model: "flash", language: "zh", terms: ["My Word"], enabled: enabled)
            XCTAssertEqual(text, "heard")
            let sent = try XCTUnwrap(StubProtocol.requests.last)
            XCTAssertEqual(sent.request.url?.path, "/v1beta/models/flash:generateContent")
            let contents = try XCTUnwrap(sent.body["contents"] as? [[String: Any]])
            let parts = try XCTUnwrap(contents.first?["parts"] as? [[String: Any]])
            let prompt = try XCTUnwrap(parts.first?["text"] as? String)
            XCTAssertTrue(prompt.contains("The main language is zh. Names that may occur: My Word"))
            XCTAssertEqual(prompt.contains("Supabase"), enabled)
            XCTAssertEqual((parts.last?["inline_data"] as? [String: String])?["data"], "AAE=")
        }
    }

    func testGPTRejectionNeverResendsAudio() async throws {
        StubProtocol.responses = [(400, "{}")]
        do {
            _ = try await speech(client(.openAI))
            XCTFail("expected API error")
        } catch { XCTAssertTrue(error is AIError) }
        XCTAssertEqual(StubProtocol.requests.count, 1)
    }

    func testAnthropicRequest() async throws {
        StubProtocol.responses = [(200, #"{"content":[{"type":"text","text":"hi"}]}"#)]
        let answer = try await complete(client(.anthropic))
        XCTAssertEqual(answer, "hi")
        let sent = try XCTUnwrap(StubProtocol.requests.first)
        XCTAssertEqual(sent.request.url?.absoluteString, "https://api.anthropic.com/v1/messages")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "x-api-key"), "test-key")
        XCTAssertEqual(sent.request.value(forHTTPHeaderField: "anthropic-version"), "2023-06-01")
        XCTAssertNil(sent.request.value(forHTTPHeaderField: "Authorization"))
        XCTAssertEqual(sent.body["system"] as? String, "sys")
        XCTAssertEqual(sent.body["max_tokens"] as? Int, 8192)
        XCTAssertEqual(sent.body["messages"] as? [[String: String]], [["role": "user", "content": "usr"]])
    }

    func testRetriesWithoutReasoningEffortWhenItIsRejected() async throws {
        StubProtocol.responses = [(400, #"{"error":{"message":"Unsupported parameter: reasoning_effort"}}"#), (200, openAIAnswer)]
        let answer = try await complete(client(.openAI))
        XCTAssertEqual(answer, "hi")
        XCTAssertEqual(StubProtocol.requests.count, 2)
        XCTAssertNil(StubProtocol.requests.last?.body["reasoning_effort"])
    }

    func testPlainHTTPToAnotherHostIsRefusedBeforeSending() async {
        let message = await errorMessage(client(.custom, baseURL: "http://example.com/v1"))
        XCTAssertTrue(message.contains("https"), message)
        XCTAssertTrue(StubProtocol.requests.isEmpty)
    }

    func testWrongKeyGivesAReadableError() async {
        StubProtocol.responses = [(401, #"{"error":{"message":"bad key"}}"#)]
        let message = await errorMessage(client(.openAI))
        XCTAssertEqual(message, "OpenAI：API Key 无效或没有权限（bad key）")
    }

    func testConnectionProblemsGiveReadableErrors() async {
        let expected: [(URLError.Code, String)] = [
            (.notConnectedToInternet, "没有联网，连不上 OpenAI"), (.cannotFindHost, "找不到 OpenAI 的地址，请检查网络和服务地址"),
            (.networkConnectionLost, "和 OpenAI 的连接中断"), (.timedOut, "OpenAI 没有及时回应"),
        ]
        for (code, text) in expected {
            StubProtocol.failure = code
            let message = await errorMessage(client(.openAI))
            XCTAssertEqual(message, text)
        }
        // Any other reason comes from macOS. A full stop follows it later, so it must not bring its own.
        StubProtocol.failure = .secureConnectionFailed
        let other = await errorMessage(client(.openAI))
        XCTAssertTrue(other.hasPrefix("连不上 OpenAI："), other)
        XCTAssertFalse(other.hasSuffix("。") || other.hasSuffix("."), other)
    }

    func testUnreadableAnswerIsAnError() async {
        StubProtocol.responses = [(200, "<html>login</html>")]
        let message = await errorMessage(client(.openAI))
        XCTAssertEqual(message, "OpenAI 的回应无法读取")
    }

    func testModelListStripsTheModelsPrefix() async throws {
        StubProtocol.responses = [(200, #"{"data":[{"id":"models/b"},{"id":"a"}]}"#)]
        let models = try await client(.gemini).listModels()
        XCTAssertEqual(models, ["a", "b"])
    }
}
