import Foundation

/// The Claude API, with the user's own key.
public struct ClaudeAPI: Wire {
    var key: () -> String? = { Keys.read(.anthropic) }
    var session = URLSession.forPlanning()

    /// What to send back of a reply. If another model took over partway, the first one's thinking and tool calls don't count.
    static func replayable(_ content: [JSON]) -> [JSON] {
        guard let boundary = content.lastIndex(where: { $0["type"] as? String == "fallback" }) else { return content }
        return content.enumerated().filter { i, b in
            i >= boundary || !["thinking", "redacted_thinking", "tool_use"].contains(b["type"] as? String ?? "")
        }.map(\.element)
    }

    static func blocks(_ r: ToolResult) -> [JSON] {
        let out: [JSON] = r.content.compactMap { c in
            if c["type"] as? String == "image" {
                return ["type": "image", "source": ["type": "base64", "media_type": c["mimeType"] ?? "image/jpeg", "data": c["data"] ?? ""] as JSON]
            }
            guard let t = c["text"] as? String, !t.isEmpty else { return nil }
            return ["type": "text", "text": t]
        }
        return out.isEmpty ? [["type": "text", "text": "(no output)"]] : out
    }

    // MARK: Request

    static func modelID(_ name: String) -> String {
        ["opus": "claude-opus-5-5", "sonnet": "claude-sonnet-5-5", "haiku": "claude-haiku-5-5", "fable": "claude-fable-5-2"][name] ?? name
    }

    static let tools: [JSON] = Tools.definitions.map {
        ["name": $0["name"]!, "description": $0["description"]!, "input_schema": $0["inputSchema"]!]
    }

    static func body(_ config: Config, _ history: [JSON]) throws -> (Data, betas: [String]) {
        let model = modelID(config.model)
        var betas = ["compact-2026-01-12"]
        var body: JSON = [
            "model": model, "max_tokens": 16000, "stream": true, "system": Brain.prompt(config), "tools": tools, "messages": history,
            "thinking": ["type": "adaptive"], "output_config": ["effort": config.effort], "cache_control": ["type": "ephemeral"],
            // Long conversations are summarised by the API, which also limits what each request costs.
            "context_management": ["edits": [["type": "compact_20260112", "trigger": ["type": "input_tokens", "value": 100_000] as JSON] as JSON]] as JSON,
        ]
        // If a safety check declines by mistake, another Claude model answers instead.
        if ["claude-opus-5", "claude-sonnet-5-5", "claude-fable-5"].contains(where: model.hasPrefix) {
            body["fallbacks"] = "default"
            betas.append("server-side-fallback-2026-07-01")
        }
        // Sorted, so the same history is always the same bytes and stays cached.
        return (try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes]), betas)
    }

    private static func urlRequest(_ path: String, key: String) -> URLRequest {
        var r = URLRequest(url: URL(string: "https://api.anthropic.com/v1/" + path)!)
        r.setValue(key, forHTTPHeaderField: "x-api-key")
        r.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        return r
    }

    func warm(_ config: Config) async { await session.connect("https://api.anthropic.com/") }

    func user(_ text: String) -> JSON { ["role": "user", "content": [["type": "text", "text": text] as JSON]] }

    func results(_ r: [(id: String, result: ToolResult)]) -> [JSON] {
        [["role": "user", "content": r.map {
            ["type": "tool_result", "tool_use_id": $0.id, "content": ClaudeAPI.blocks($0.result), "is_error": $0.result.isError] as JSON
        }]]
    }

    func request(_ config: Config, _ history: [JSON], onText: (String) -> Void) async throws -> Reply {
        guard let key = key() else { throw TurnFailure("Add your Claude API key first: open Settings > AI.", undo: true) }
        var r = ClaudeAPI.urlRequest("messages", key: key)
        let (body, betas) = try ClaudeAPI.body(config, history)
        r.httpMethod = "POST"
        r.httpBody = body
        r.setValue("application/json", forHTTPHeaderField: "content-type")
        r.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta")
        let (lines, status, data) = try await session.stream(r)
        guard let lines else { throw ClaudeAPI.failure(status, data) }
        var stream = ClaudeStream()
        for try await line in lines where line.hasPrefix("data:") {
            if let t = try stream.feed(line.dropFirst(5)) { onText(t) }
            if stream.done { return try ClaudeAPI.reply(stream) }
        }
        try Task.checkCancellation()
        throw TurnFailure("The connection to Claude was lost. Try again.", undo: false)
    }

    private static func reply(_ stream: ClaudeStream) throws -> Reply {
        switch stream.stop {
        case "refusal": throw TurnFailure("Claude declined this request.", undo: true)
        case "max_tokens", "model_context_window_exceeded": throw TurnFailure("The reply was too long and was cut off. Try a smaller request.", undo: true)
        default: break
        }
        let content = replayable(stream.content)
        return Reply(items: content.isEmpty ? [] : [["role": "assistant", "content": content]],
                     calls: content.filter { $0["type"] as? String == "tool_use" }
                        .map { ($0["id"] as? String ?? "", $0["name"] as? String ?? "", $0["input"] as? JSON ?? [:]) },
                     replacesHistory: content.contains { $0["type"] as? String == "compaction" && $0["content"] is String })
    }

    static func failure(_ status: Int, _ data: Data) -> TurnFailure {
        let error = ((try? JSONSerialization.jsonObject(with: data)) as? JSON)?["error"] as? JSON
        let detail = error?["message"] as? String ?? "error \(status)"
        switch status {
        case 401: return TurnFailure("Claude didn't accept your API key. Open Settings > AI to replace it.", undo: true)
        case 402: return TurnFailure("Your Claude API account has a billing problem: \(detail)", undo: true)
        case 429: return TurnFailure("You've reached your Claude API limit. Wait a little, then try again.", undo: false)
        case 500...: return TurnFailure("Claude is busy or unavailable right now. Try again in a moment.", undo: false)
        default: return TurnFailure("Claude couldn't handle this request: \(detail)", undo: true)
        }
    }

    /// Checks a key without using any tokens. Returns what is wrong, or nil if it works.
    public static func problem(withKey key: String, model: String) async -> String? {
        guard key.allSatisfy({ $0.isASCII && !$0.isWhitespace }), !key.isEmpty else { return "That doesn't look like an API key." }
        do {
            let (data, response) = try await URLSession(configuration: .ephemeral).data(for: urlRequest("models/" + modelID(model), key: key))
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            if status == 200 { return nil }
            return status == 401 ? "Claude didn't accept this key. Check that you copied all of it." : failure(status, data).message
        } catch { return "Could not reach Claude: \(error.localizedDescription)" }
    }
}

/// Puts a streamed reply back together.
struct ClaudeStream {
    private(set) var content: [JSON] = []
    private(set) var stop = ""
    private(set) var done = false
    private var input = ""

    /// Returns text to show, if this event has any.
    mutating func feed(_ line: Substring) throws -> String? {
        guard let e = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? JSON else { return nil }
        switch e["type"] as? String {
        case "content_block_start":
            content.append(e["content_block"] as? JSON ?? [:])
            input = ""
        case "content_block_delta":
            guard let d = e["delta"] as? JSON, !content.isEmpty else { return nil }
            if let part = d["partial_json"] as? String { input += part; return nil }
            for (k, v) in d where k != "type" {
                // Text, thinking and signatures arrive in pieces.
                if let old = content[content.count - 1][k] as? String, let new = v as? String { content[content.count - 1][k] = old + new }
                else { content[content.count - 1][k] = v }
            }
            return d["type"] as? String == "text_delta" ? d["text"] as? String : nil
        case "content_block_stop":
            guard !content.isEmpty, !input.isEmpty else { return nil }
            guard let parsed = (try? JSONSerialization.jsonObject(with: Data(input.utf8))) as? JSON else {
                // Cut off partway; the stop reason that follows says why.
                content.removeLast(); input = ""
                return nil
            }
            content[content.count - 1]["input"] = parsed
            input = ""
        case "message_delta": stop = (e["delta"] as? JSON)?["stop_reason"] as? String ?? stop
        case "message_stop": done = true
        case "error":
            throw TurnFailure("Claude is busy or unavailable right now. Try again in a moment.", undo: false)
        default: break
        }
        return nil
    }
}
