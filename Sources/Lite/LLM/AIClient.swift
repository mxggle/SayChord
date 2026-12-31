import Foundation

struct AIError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// Talks to every supported service. Anthropic has its own format, all others use the OpenAI one.
struct AIClient {
    let service: AIService
    var key: String?
    var session: URLSession = .shared

    init(_ service: AIService, key: String? = nil, session: URLSession = .shared) {
        self.service = service
        self.key = key ?? Keychain.key(for: service.id)
        self.session = session
    }

    // MARK: Text

    func complete(model: String, system: String, user: String, timeout: TimeInterval,
                  fastCleanup: Bool = false, effort: String? = nil, tier: String? = nil) async throws -> String {
        if service.kind == .anthropic {
            let body: [String: Any] = [
                "model": model, "max_tokens": 8192, "system": system, "messages": [["role": "user", "content": user]],
            ]
            let json = try await send(try request("messages", json: body, timeout: timeout))
            let blocks = json["content"] as? [[String: Any]] ?? []
            return blocks.compactMap { $0["text"] as? String }.joined()
        }
        var body: [String: Any] = [
            "model": model, "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        ]
        // Cleanup needs no long thinking. Models without this setting answer 400, then it is left out.
        let setsEffort = service.kind == .openAI || service.kind == .gemini
        if setsEffort { body["reasoning_effort"] = effort ?? (fastCleanup ? "none" : "low") }
        if let tier, service.kind == .openAI { body["service_tier"] = tier }
        var json: [String: Any]
        do {
            json = try await send(try request("chat/completions", json: body, timeout: timeout))
        } catch let error as AIError where setsEffort && !fastCleanup && error.message.contains("reasoning") {
            body["reasoning_effort"] = nil
            json = try await send(try request("chat/completions", json: body, timeout: timeout))
        }
        let choice = (json["choices"] as? [[String: Any]])?.first
        return (choice?["message"] as? [String: Any])?["content"] as? String ?? ""
    }

    func listModels() async throws -> [String] {
        let json = try await send(try request("models", timeout: 15))
        let ids = (json["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        return ids.map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 }.sorted()
    }

    // MARK: Speech

    func transcribe(wav: Data, model: String, language: String?, vocabulary: SpeechVocabulary, timeout: TimeInterval) async throws -> String {
        if service.kind == .gemini { return try await transcribeWithGemini(wav: wav, model: model, language: language, vocabulary: vocabulary, timeout: timeout) }
        let boundary = "lite-\(UUID().uuidString)"
        var fields = [("model", model), ("response_format", "json")]
        if case .keywords(let words) = vocabulary, SpeechVocabulary.supportsKeywords(service, model: model) {
            if let language { fields.append(("languages[]", language)) }
            fields += words.map { ("keywords[]", $0) }
        } else {
            if let language { fields.append(("language", language)) }
            if case .prompt(let prompt) = vocabulary { fields.append(("prompt", prompt)) }
        }
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
        body.append(wav)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        var r = try request("audio/transcriptions", timeout: timeout)
        r.httpMethod = "POST"
        r.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        r.httpBody = body
        return try await send(r)["text"] as? String ?? ""
    }

    /// Gemini has no transcription endpoint in its OpenAI format, so this uses its own one.
    private func transcribeWithGemini(wav: Data, model: String, language: String?, vocabulary: SpeechVocabulary, timeout: TimeInterval) async throws -> String {
        var prompt = "Transcribe the speech in this audio exactly as spoken, in the language or languages spoken. Return only the transcript. Return nothing if there is no speech."
        if let language { prompt += " The main language is \(language)." }
        if case .prompt(let words) = vocabulary { prompt += " Names that may occur: \(words)." }
        let base = service.baseURL.replacingOccurrences(of: "/openai", with: "")
        var r = URLRequest(url: try checked("\(trimmed(base))/models/\(model):generateContent"), timeoutInterval: timeout)
        r.httpMethod = "POST"
        r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        r.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        r.httpBody = try JSONSerialization.data(withJSONObject: ["contents": [["parts": [
            ["text": prompt], ["inline_data": ["mime_type": "audio/wav", "data": wav.base64EncodedString()]],
        ]]]])
        let json = try await send(r)
        let content = (json["candidates"] as? [[String: Any]])?.first?["content"] as? [String: Any]
        return (content?["parts"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
    }

    // MARK: Requests

    private func trimmed(_ url: String) -> String {
        var url = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while url.hasSuffix("/") { url.removeLast() }
        return url
    }

    private func checked(_ address: String) throws -> URL {
        guard let url = URL(string: address), let scheme = url.scheme, url.host() != nil else { throw AIError(message: "服务地址无效") }
        // A key, a recording or dictated text must not cross the network unencrypted.
        guard scheme == "https" || service.isLocal else { throw AIError(message: "非本机服务必须使用 https 地址") }
        return url
    }

    private func request(_ path: String, json: [String: Any]? = nil, timeout: TimeInterval) throws -> URLRequest {
        var r = URLRequest(url: try checked("\(trimmed(service.baseURL))/\(path)"), timeoutInterval: timeout)
        if let key, !key.isEmpty {
            if service.kind == .anthropic { r.setValue(key, forHTTPHeaderField: "x-api-key") }
            else { r.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        }
        if service.kind == .anthropic { r.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version") }
        if let json {
            r.httpMethod = "POST"
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return r
    }

    private func send(_ request: URLRequest) async throws -> [String: Any] {
        let data: Data, response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: throw AIError(message: "\(service.name) 没有及时回应")
            case .cannotConnectToHost where service.isLocal: throw AIError(message: "\(service.name) 没有在运行")
            case .cancelled: throw CancellationError()
            case .notConnectedToInternet, .dataNotAllowed: throw AIError(message: "没有联网，连不上 \(service.name)")
            case .cannotFindHost, .dnsLookupFailed: throw AIError(message: "找不到 \(service.name) 的地址，请检查网络和服务地址")
            case .networkConnectionLost: throw AIError(message: "和 \(service.name) 的连接中断")
            default:
                // The sentence is continued, so its own full stop has to go.
                let reason = error.localizedDescription.trimmingCharacters(in: CharacterSet(charactersIn: "。. "))
                throw AIError(message: "连不上 \(service.name)：\(reason)")
            }
        }
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let detail = (json?["error"] as? [String: Any])?["message"] as? String ?? json?["error"] as? String ?? ""
            let reason = switch status {
            case 401, 403: "API Key 无效或没有权限"
            case 404: "地址或模型不存在"
            case 429: "额度用完或请求太频繁"
            default: "服务返回错误 \(status)"
            }
            throw AIError(message: "\(service.name)：\(reason)\(detail.isEmpty ? "" : "（\(detail.prefix(200))）")")
        }
        guard let json else { throw AIError(message: "\(service.name) 的回应无法读取") }
        return json
    }
}
