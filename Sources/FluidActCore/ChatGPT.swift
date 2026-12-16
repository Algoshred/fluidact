import Foundation

/// The Responses API, paid for by the user's ChatGPT plan through Sign in with ChatGPT.
/// This route needs `store: false`, streaming, and tools grouped in a namespace.
struct ChatGPT: Wire {
    var account = ChatGPTAccount.shared
    var session = URLSession.forPlanning()

    static let usageSettings = URL(string: "https://chatgpt.com/settings/usage")!

    func user(_ text: String) -> JSON { ["type": "message", "role": "user", "content": [["type": "input_text", "text": text] as JSON]] }

    func results(_ r: [(id: String, result: ToolResult)]) -> [JSON] {
        r.map { id, result in
            var output: [JSON] = result.content.compactMap { c in
                if c["type"] as? String == "image" {
                    return ["type": "input_image", "detail": "auto", "image_url": "data:\(c["mimeType"] ?? "image/jpeg");base64,\(c["data"] ?? "")"]
                }
                guard let t = c["text"] as? String, !t.isEmpty else { return nil }
                return ["type": "input_text", "text": t]
            }
            // There is no error flag here, so say it in words.
            if result.isError { output.insert(["type": "input_text", "text": "This failed:"], at: 0) }
            if output.isEmpty { output = [["type": "input_text", "text": "(no output)"]] }
            return ["type": "function_call_output", "call_id": id, "output": output]
        }
    }

    static let tools: [JSON] = [["type": "namespace", "name": "mac", "description": "Operate the user's Mac", "tools": Tools.definitions.map {
        ["type": "function", "name": $0["name"]!, "description": $0["description"]!, "parameters": $0["inputSchema"]!, "strict": false] as JSON
    }]]

    static func body(_ config: Config, _ history: [JSON], model: String) throws -> Data {
        let body: JSON = [
            "model": model, "instructions": Brain.prompt(config), "input": history, "tools": tools, "store": false, "stream": true,
            "reasoning": ["effort": config.effort],
            // Long conversations are summarised by the API.
            "context_management": [["type": "compaction", "compact_threshold": 100_000] as JSON],
        ]
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    func warm(_ config: Config) async {
        async let connected: Void = session.connect("https://api.openai.com/")
        // The sign-in and the default model are looked up before each request; this has them ready.
        if let token = try? await account.token(), config.chatgptModel == nil { _ = try? await account.defaultModel(token) }
        await connected
    }

    func request(_ config: Config, _ history: [JSON], onText: (String) -> Void) async throws -> Reply {
        var renewed = false
        while true {
            let token = try await account.token(renew: renewed)
            let model: String
            if let chosen = config.chatgptModel { model = chosen } else { model = try await account.defaultModel(token) }
            var r = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
            r.httpMethod = "POST"
            r.httpBody = try ChatGPT.body(config, history, model: model)
            r.setValue("application/json", forHTTPHeaderField: "content-type")
            r.setValue("Bearer " + token, forHTTPHeaderField: "authorization")
            let (lines, status, data) = try await session.stream(r)
            guard let lines else {
                if status == 401, !renewed { renewed = true; continue }
                throw ChatGPT.failure(status, (try? JSONSerialization.jsonObject(with: data)) as? JSON ?? [:])
            }
            var items: [JSON] = []
            for try await line in lines where line.hasPrefix("data:") {
                guard let e = (try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8))) as? JSON else { continue }
                switch e["type"] as? String {
                case "response.output_text.delta", "response.refusal.delta": onText(e["delta"] as? String ?? "")
                case "response.output_item.done": if let item = e["item"] as? JSON { items.append(item) }
                case "response.completed": return ChatGPT.reply(items)
                case "response.incomplete": throw TurnFailure("The reply was cut off. Try a smaller request.", undo: true)
                case "response.failed": throw ChatGPT.failure(0, e["response"] as? JSON ?? [:])
                case "error": throw ChatGPT.failure(0, e["error"] is JSON ? e : ["error": e])
                default: break
                }
            }
            try Task.checkCancellation()
            throw TurnFailure("The connection to ChatGPT was lost. Try again.", undo: false)
        }
    }

    static func reply(_ items: [JSON]) -> Reply {
        var items = items, replaces = false
        if let i = items.lastIndex(where: { $0["type"] as? String == "compaction" }) { items.removeFirst(i); replaces = true }
        let calls = items.filter { $0["type"] as? String == "function_call" }.map { c -> (String, String, JSON?) in
            let text = c["arguments"] as? String ?? ""
            let args = text.isEmpty ? [:] : (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? JSON
            return (c["call_id"] as? String ?? "", c["name"] as? String ?? "", args)
        }
        return Reply(items: items, calls: calls, replacesHistory: replaces)
    }

    static func failure(_ status: Int, _ body: JSON) -> TurnFailure {
        let error = body["error"] as? JSON
        let code = error?["code"] as? String ?? "", detail = error?["message"] as? String ?? body["detail"] as? String ?? "error \(status)"
        switch code {
        case "subscription_sharing_usage_limit_exceeded":
            return TurnFailure("You've reached a usage limit for your ChatGPT plan, or for FluidAct. Choose Manage usage to check it.", undo: false)
        case "subscription_sharing_user_not_eligible":
            return TurnFailure("This ChatGPT account can't be used here. It needs a Plus or Pro plan. Open Settings > AI for other options.", undo: true)
        case "subscription_sharing_usage_unavailable", "subscription_sharing_user_unavailable", "server_is_overloaded", "server_error":
            return TurnFailure("ChatGPT is busy or unavailable right now. Try again in a moment.", undo: false)
        default: break
        }
        switch status {
        case 401: return TurnFailure("ChatGPT didn't accept your sign-in. Open Settings > AI and sign in again.", undo: true)
        case 429: return TurnFailure("ChatGPT is limiting requests. Wait a little, then try again.", undo: false)
        case 500...: return TurnFailure("ChatGPT is busy or unavailable right now. Try again in a moment.", undo: false)
        default: return TurnFailure("ChatGPT couldn't handle this request: \(detail)", undo: true)
        }
    }
}
