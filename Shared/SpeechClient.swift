import Foundation

struct SpeechError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// 客户端只做三件事：把录音发到 /v1/audio/transcriptions、拿回 text、交给调用方。
/// 识别用什么模型、要不要 LLM 润色、路由到哪个后端，全是服务端的事。
enum SpeechClient {

    static func transcribe(audioFile: URL, timeout: TimeInterval = 60) async throws -> String {
        guard let root = apiRoot(Cfg.baseURL), let url = URL(string: root + "/audio/transcriptions") else {
            throw SpeechError(message: "还没设置服务端地址")
        }

        let boundary = "VoiceKey-\(UUID().uuidString)"
        var body = Data()

        func field(_ name: String, _ value: String) {
            body.addString("--\(boundary)\r\n")
            body.addString("Content-Disposition: form-data; name=\"\(name)\"\r\n\r\n")
            body.addString(value + "\r\n")
        }

        // 语言只是个提示，不参与任何决策；留空就让服务端自己判断。
        if !Cfg.language.isEmpty { field("language", Cfg.language) }
        field("response_format", "json")

        body.addString("--\(boundary)\r\n")
        body.addString("Content-Disposition: form-data; name=\"file\"; filename=\"voice.wav\"\r\n")
        body.addString("Content-Type: audio/wav\r\n\r\n")
        if let audio = try? Data(contentsOf: audioFile) {
            body.append(contentsOf: audio)
        }
        body.addString("\r\n--\(boundary)--\r\n")

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if !Cfg.token.isEmpty {
            request.setValue("Bearer \(Cfg.token)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = body

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw SpeechError(message: "没有收到 HTTP 响应")
        }
        guard (200..<300).contains(http.statusCode) else {
            throw SpeechError(message: "服务端 \(http.statusCode)：\(bodySnippet(data))")
        }

        if let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] {
            if let t = obj["text"] as? String { return t }
            if let t = obj["transcript"] as? String { return t }
        }

        let raw = (String(data: data, encoding: .utf8) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { throw SpeechError(message: "服务端没返回文字") }
        return raw
    }

    /// 用户填 http://host:8080 就能用；填完整端点也认。
    private static func apiRoot(_ rawBase: String) -> String? {
        var s = rawBase.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        while s.hasSuffix("/") { s.removeLast() }
        if let r = s.range(of: "/audio/transcriptions") {
            s = String(s[..<r.lowerBound])
        }
        if s.hasSuffix("/v1") { return s }
        return s + "/v1"
    }

    private static func bodySnippet(_ data: Data) -> String {
        let raw = String(data: data, encoding: .utf8) ?? ""
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "(空响应)" : String(trimmed.prefix(160))
    }
}

private extension Data {
    mutating func addString(_ text: String) {
        if let d = text.data(using: .utf8) { append(contentsOf: d) }
    }
}
