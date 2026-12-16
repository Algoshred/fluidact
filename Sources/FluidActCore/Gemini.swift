import Foundation

/// Google's Gemini API, with the user's own key from Google AI Studio.
/// Replies are kept exactly as they arrive: Gemini 3 and later attach thought signatures to them, which must be sent back unchanged.
public struct Gemini: Wire {
    var key: () -> String? = { Keys.read(.gemini) }
    var session = URLSession.forPlanning()

    static let base = "https://generativelanguage.googleapis.com/v1beta/"

    // MARK: Models

    public struct Model: Equatable { public let id: String, name: String }

    /// The usable models, newest first, cached for each key.
    private static var cache: [String: [Model]] = [:]
    private static let lock = NSLock()

    public static func models(key: String, session: URLSession = .init(configuration: .ephemeral)) async throws -> [Model] {
        if let known = lock.withLock({ cache[key] }) { return known }
        var found: [Model] = [], page: String?
        repeat {
            var r = request("models?pageSize=1000" + (page.map { "&pageToken=\($0)" } ?? ""), key: key)
            r.httpMethod = "GET"
            let (data, response) = try await session.data(for: r)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200, let body = (try? JSONSerialization.jsonObject(with: data)) as? JSON else { throw failure(status, data) }
            for m in body["models"] as? [JSON] ?? [] {
                guard let name = m["name"] as? String, (m["supportedGenerationMethods"] as? [String] ?? []).contains("generateContent") else { continue }
                let id = name.hasPrefix("models/") ? String(name.dropFirst(7)) : name
                if usable(id) { found.append(Model(id: id, name: m["displayName"] as? String ?? id)) }
            }
            page = body["nextPageToken"] as? String
        } while page?.isEmpty == false
        found.sort { version($0.id) > version($1.id) || version($0.id) == version($1.id) && $0.id < $1.id }
        lock.withLock { cache[key] = found }
        return found
    }

    /// Chat models that can use tools: not image, speech, transcription, embedding or live-audio models.
    static func usable(_ id: String) -> Bool {
        id.hasPrefix("gemini-") && !["image", "nano-banana", "tts", "audio", "transcribe", "live", "embedding", "robotics", "computer-use", "native"].contains(where: id.contains)
    }

    /// 3.8 for gemini-3.8-flash. Unknown forms sort last.
    static func version(_ id: String) -> Double {
        let parts = id.split(separator: "-")
        return parts.count > 1 ? Double(parts[1]) ?? 0 : 0
    }

    /// The newest stable Flash model: fast, which matters when a task takes many steps. Stable models come before previews,
    /// and Pro can be chosen in Settings.
    static func best(_ models: [Model]) -> String? {
        let ids = models.map(\.id)
        let stable = ids.filter { !$0.contains("preview") && !$0.contains("exp") && !$0.contains("latest") }
        let pool = stable.isEmpty ? ids : stable
        return pool.first { $0.contains("-flash") && !$0.contains("lite") } ?? pool.first
    }

    private func model(_ config: Config, key: String) async throws -> String {
        if let chosen = config.geminiModel { return chosen }
        guard let id = Gemini.best(try await Gemini.models(key: key)) else { throw TurnFailure("Google lists no Gemini models for this key.", undo: true) }
        return id
    }

    // MARK: History

    func user(_ text: String) -> JSON { ["role": "user", "parts": [["text": text] as JSON]] }

    /// Gemini needs the tool's name with its result, so it travels in the call's id.
    static func callID(name: String, id: String?) -> String { name + "\u{1F}" + (id ?? "") }
    static func split(_ callID: String) -> (name: String, id: String?) {
        let p = callID.split(separator: "\u{1F}", maxSplits: 1, omittingEmptySubsequences: false)
        return (String(p[0]), p.count > 1 && !p[1].isEmpty ? String(p[1]) : nil)
    }

    /// Screenshots follow the results as ordinary images, which every Gemini model accepts.
    func results(_ r: [(id: String, result: ToolResult)]) -> [JSON] {
        var parts: [JSON] = [], images: [JSON] = []
        for (callID, result) in r {
            let (name, id) = Gemini.split(callID)
            let text = result.content.compactMap { $0["text"] as? String }.filter { !$0.isEmpty }.joined(separator: "\n")
            var response: JSON = ["name": name, "response": [result.isError ? "error" : "output": text.isEmpty ? "(no output)" : text] as JSON]
            if let id { response["id"] = id }
            parts.append(["functionResponse": response])
            for c in result.content where c["type"] as? String == "image" {
                images.append(["inlineData": ["mimeType": c["mimeType"] ?? "image/jpeg", "data": c["data"] ?? ""] as JSON])
            }
        }
        if !images.isEmpty { parts.append(["text": "The screenshot from the tool result above:"]); parts += images }
        return [["role": "user", "parts": parts]]
    }

    // MARK: Request

    static let tools: [JSON] = [["functionDeclarations": Tools.definitions.map {
        ["name": $0["name"]!, "description": $0["description"]!, "parametersJsonSchema": $0["inputSchema"]!] as JSON
    }]]

    static func body(_ config: Config, _ history: [JSON], model: String) throws -> Data {
        var body: JSON = [
            "systemInstruction": ["parts": [["text": Brain.prompt(config)] as JSON]] as JSON,
            "contents": history, "tools": tools,
        ]
        // Thinking levels exist from Gemini 3 on; earlier models reject them.
        if version(model) >= 3 {
            let level = ["low": "LOW", "medium": "MEDIUM", "high": "HIGH"][config.effort] ?? "LOW"
            body["generationConfig"] = ["thinkingConfig": ["thinkingLevel": level]]
        }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    private static func request(_ path: String, key: String) -> URLRequest {
        var r = URLRequest(url: URL(string: base + path)!)
        r.setValue(key, forHTTPHeaderField: "x-goog-api-key")   // never in the address, where it could end up in logs
        return r
    }

    func warm(_ config: Config) async {
        async let connected: Void = session.connect(Gemini.base)
        // Which model to use may need a lookup; this has it ready.
        if let key = key() { _ = try? await model(config, key: key) }
        await connected
    }

    func request(_ config: Config, _ history: [JSON], onText: (String) -> Void) async throws -> Reply {
        guard let key = key() else { throw TurnFailure("Add your Google API key first: open Settings > AI.", undo: true) }
        let model = try await model(config, key: key)
        var r = Gemini.request("models/\(model):streamGenerateContent?alt=sse", key: key)
        r.httpMethod = "POST"
        r.httpBody = try Gemini.body(config, history, model: model)
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        let (lines, status, data) = try await session.stream(r)
        guard let lines else { throw Gemini.failure(status, data) }
        var stream = GeminiStream()
        for try await line in lines where line.hasPrefix("data:") {
            if let t = try stream.feed(line.dropFirst(5)) { onText(t) }
        }
        try Task.checkCancellation()
        return try stream.reply()
    }

    static func failure(_ status: Int, _ data: Data) -> TurnFailure {
        let error = ((try? JSONSerialization.jsonObject(with: data)) as? JSON)?["error"] as? JSON
        let detail = error?["message"] as? String ?? "error \(status)"
        let rejected = detail.lowercased().contains("api key") || String(decoding: data, as: UTF8.self).contains("API_KEY_INVALID")
        switch status {
        case 400 where rejected, 401, 403: return TurnFailure("Google didn't accept your API key. Open Settings > AI to replace it.", undo: true)
        case 429: return TurnFailure("You've reached your Gemini API limit. Wait a little, then try again.", undo: false)
        case 500...: return TurnFailure("Gemini is busy or unavailable right now. Try again in a moment.", undo: false)
        default: return TurnFailure("Gemini couldn't handle this request: \(detail)", undo: true)
        }
    }

    /// Checks a key by listing models, which uses no tokens. Returns what is wrong, or nil if it works.
    public static func problem(withKey key: String) async -> String? {
        guard key.allSatisfy({ $0.isASCII && !$0.isWhitespace }), !key.isEmpty else { return "That doesn't look like an API key." }
        do {
            lock.withLock { cache[key] = nil }
            return try await models(key: key).isEmpty ? "This key works, but Google lists no Gemini models for it." : nil
        } catch let f as TurnFailure {
            return f.message.contains("didn't accept") ? "Google didn't accept this key. Check that you copied all of it." : f.message
        } catch { return "Could not reach Google: \(error.localizedDescription)" }
    }
}

/// Puts a streamed reply back together. Parts are kept as they arrive; only plain text is joined up.
struct GeminiStream {
    private(set) var parts: [JSON] = []
    private(set) var finish: String?
    private var blocked: String?

    mutating func feed(_ line: Substring) throws -> String? {
        guard let e = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? JSON else { return nil }
        if let error = e["error"] as? JSON { throw TurnFailure("Gemini stopped: \(error["message"] as? String ?? "an error")", undo: false) }
        if let reason = (e["promptFeedback"] as? JSON)?["blockReason"] as? String { blocked = reason }
        guard let candidate = (e["candidates"] as? [JSON])?.first else { return nil }
        if let f = candidate["finishReason"] as? String { finish = f }
        var shown = ""
        for part in (candidate["content"] as? JSON)?["parts"] as? [JSON] ?? [] {
            let plain = part.keys.allSatisfy { $0 == "text" }
            if plain, let text = part["text"] as? String, let last = parts.last, last.keys.allSatisfy({ $0 == "text" }), let before = last["text"] as? String {
                parts[parts.count - 1]["text"] = before + text
            } else {
                parts.append(part)
            }
            if part["thought"] as? Bool != true, let text = part["text"] as? String { shown += text }
        }
        return shown.isEmpty ? nil : shown
    }

    func reply() throws -> Reply {
        if blocked != nil { throw TurnFailure("Gemini declined this request.", undo: true) }
        switch finish {
        case "STOP"?: break
        case nil: throw TurnFailure("The connection to Gemini was lost. Try again.", undo: false)
        case "MAX_TOKENS"?: throw TurnFailure("The reply was too long and was cut off. Try a smaller request.", undo: true)
        case "MALFORMED_FUNCTION_CALL"?, "UNEXPECTED_TOOL_CALL"?: throw TurnFailure("Gemini made a mistake using a tool. Try again.", undo: true)
        case let reason?:
            if ["SAFETY", "RECITATION", "PROHIBITED_CONTENT", "BLOCKLIST", "SPII", "LANGUAGE"].contains(reason) { throw TurnFailure("Gemini declined this request.", undo: true) }
            throw TurnFailure("Gemini stopped early (\(reason.lowercased().replacingOccurrences(of: "_", with: " "))). Try again.", undo: true)
        }
        let calls = parts.compactMap { p -> (String, String, JSON?)? in
            guard let c = p["functionCall"] as? JSON, let name = c["name"] as? String else { return nil }
            return (Gemini.callID(name: name, id: c["id"] as? String), name, c["args"] as? JSON ?? [:])
        }
        return Reply(items: parts.isEmpty ? [] : [["role": "model", "parts": parts]], calls: calls)
    }
}
