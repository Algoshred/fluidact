import XCTest
@testable import FluidActCore

final class GeminiTests: XCTestCase {
    private var events: [String] = []
    private var calls: [String] = []
    private var finished: XCTestExpectation!

    override func setUp() { FakeAPI.replies = []; FakeAPI.requests = []; events = []; calls = [] }

    /// A streamed reply: each item becomes one chunk's parts; the last chunk carries the finish reason.
    private func sse(_ chunks: [[JSON]], finish: String? = "STOP") -> (status: Int, body: String) {
        let out = chunks.enumerated().map { i, parts -> String in
            var candidate: JSON = ["content": ["role": "model", "parts": parts] as JSON]
            if i == chunks.count - 1, let finish { candidate["finishReason"] = finish }
            return "data: " + String(decoding: try! JSONSerialization.data(withJSONObject: ["candidates": [candidate]]), as: UTF8.self) + "\r\n\r\n"
        }
        return (200, out.joined())
    }

    private func make(key: String? = "g-key", config: Config = Config()) -> APIPlanner {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeAPI.self]
        var config = config
        if config.geminiModel == nil { config.geminiModel = "gemini-3.8-flash" }
        return APIPlanner(Gemini(key: { key }, session: URLSession(configuration: c)), config: config, epoch: { 3 }, call: { name, args, _ in
            self.calls.append(name)
            return name == "screenshot" ? ToolResult(content: [["type": "text", "text": "Screenshot"], ["type": "image", "data": "QUJD", "mimeType": "image/jpeg"]])
                                        : .text("did \(name)")
        }, onEvent: { e in
            switch e {
            case .text(let t): self.events.append(t)
            case .finished(let error): self.events.append("END \(error ?? "ok")"); self.finished.fulfill()
            }
        })
    }
    private func ask(_ api: APIPlanner, _ text: String) {
        finished = expectation(description: text)
        api.send(text)
        wait(for: [finished], timeout: 10)
    }
    private func contents(_ i: Int) -> [JSON] { FakeAPI.requests[i].body["contents"] as? [JSON] ?? [] }
    private func parts(_ c: JSON) -> [JSON] { c["parts"] as? [JSON] ?? [] }

    func testToolLoopSendsSignaturesAndResultsBack() throws {
        let call: JSON = ["functionCall": ["name": "look", "args": JSON(), "id": "c1"] as JSON, "thoughtSignature": "sig1"]
        let shot: JSON = ["functionCall": ["name": "screenshot", "args": JSON()] as JSON]
        FakeAPI.replies = [sse([[["text": "Look"]], [["text": "ing."]], [call, shot]]), sse([[["text": "Done."]], [["text": "", "thoughtSignature": "sig2"]]]), sse([[["text": "Hi."]]])]
        let api = make()
        ask(api, "what's open")
        XCTAssertEqual(calls, ["look", "screenshot"])
        XCTAssertEqual(events, ["Look", "ing.", "\n", "Done.", "END ok"])
        ask(api, "hello")

        let first = FakeAPI.requests[0]
        XCTAssertEqual(first.headers["x-goog-api-key"], "g-key")
        let body = first.body
        XCTAssertNotNil((body["systemInstruction"] as? JSON)?["parts"])
        let declarations = ((body["tools"] as? [JSON])?.first?["functionDeclarations"] as? [JSON]) ?? []
        XCTAssertEqual(declarations.count, Tools.definitions.count)
        XCTAssertNotNil(declarations.first?["parametersJsonSchema"])
        XCTAssertEqual(((body["generationConfig"] as? JSON)?["thinkingConfig"] as? JSON)?["thinkingLevel"] as? String, "LOW")
        XCTAssertTrue((parts(contents(0)[0])[0]["text"] as? String ?? "").hasSuffix("] what's open"))

        let second = contents(1), third = contents(2)
        XCTAssertEqual(second.map { $0["role"] as? String }, ["user", "model", "user"])
        // The model's reply goes back unchanged, signature and all, with the streamed text joined up.
        XCTAssertEqual(parts(second[1]).count, 3)
        XCTAssertEqual(parts(second[1])[0]["text"] as? String, "Looking.")
        XCTAssertEqual(parts(second[1])[1]["thoughtSignature"] as? String, "sig1")
        let results = parts(second[2])
        let response = results[0]["functionResponse"] as? JSON
        XCTAssertEqual(response?["name"] as? String, "look")
        XCTAssertEqual(response?["id"] as? String, "c1")
        XCTAssertEqual((response?["response"] as? JSON)?["output"] as? String, "did look")
        XCTAssertNil((results[1]["functionResponse"] as? JSON)?["id"])
        XCTAssertEqual((results.last?["inlineData"] as? JSON)?["mimeType"] as? String, "image/jpeg")
        // A signature on the last, empty part is kept too, and earlier turns are sent exactly as before.
        XCTAssertEqual(parts(third[3]).last?["thoughtSignature"] as? String, "sig2")
        XCTAssertTrue((Array(third.prefix(3)) as NSArray).isEqual(to: second))
        XCTAssertTrue(FakeAPI.requests[0].headers.keys.contains { $0.lowercased() == "x-goog-api-key" })
    }

    func testFailures() {
        let api = make()
        FakeAPI.replies = [(400, #"{"error":{"code":400,"message":"API key not valid. Please pass a valid API key.","status":"INVALID_ARGUMENT"}}"#)]
        ask(api, "one")
        XCTAssertTrue(events.last!.contains("didn't accept your API key"), events.last!)
        FakeAPI.replies = [sse([[["text": "no"]]], finish: "SAFETY")]
        ask(api, "two")
        XCTAssertEqual(events.last, "END Gemini declined this request.")
        FakeAPI.replies = [sse([[["text": "lo"]]], finish: "MAX_TOKENS")]
        ask(api, "three")
        XCTAssertTrue(events.last!.contains("cut off"))
        FakeAPI.replies = [sse([[["text": "half"]]], finish: nil)]
        ask(api, "four")
        XCTAssertTrue(events.last!.contains("connection to Gemini was lost"))
        // A busy server is tried again, and turns that failed with undo leave nothing behind.
        FakeAPI.replies = [(503, "{}"), sse([[["text": "Hi."]]])]
        ask(api, "five")
        XCTAssertEqual(events.last, "END ok")
        // Turns refused for good (one, two, three) are dropped; a lost connection (four) is kept.
        XCTAssertEqual(contents(FakeAPI.requests.count - 1).compactMap { (($0["parts"] as? [JSON])?.first?["text"] as? String)?.split(separator: " ").last }, ["four", "five"])
        finished = nil
        ask(make(key: nil), "six")
        XCTAssertTrue(events.last!.contains("Add your Google API key"))
    }

    func testOlderModelsGetNoThinkingLevel() throws {
        var c = Config(); c.geminiModel = "gemini-2.5-flash"
        let body = try JSONSerialization.jsonObject(with: Gemini.body(c, [], model: "gemini-2.5-flash")) as? JSON
        XCTAssertNil(body?["generationConfig"])
        c.effort = "high"
        let newer = try JSONSerialization.jsonObject(with: Gemini.body(c, [], model: "gemini-4-carbon")) as? JSON
        XCTAssertEqual(((newer?["generationConfig"] as? JSON)?["thinkingConfig"] as? JSON)?["thinkingLevel"] as? String, "HIGH")
    }

    func testChoosingAModel() async throws {
        let ids = ["gemini-3.1-pro-preview", "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3-flash-preview", "gemini-3.1-flash-image",
                   "gemini-3.8-live", "text-embedding-004", "gemini-embedding-001", "imagen-4", "gemini-nano-banana-3", "gemini-3.5-transcribe",
                   "gemini-transcribe-1", "gemini-3.8-flash-tts", "gemini-2.5-computer-use-preview-10-2025"]
        XCTAssertEqual(ids.filter(Gemini.usable), ["gemini-3.1-pro-preview", "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3-flash-preview"])
        func m(_ list: [String]) -> [Gemini.Model] { list.map { Gemini.Model(id: $0, name: $0) } }
        XCTAssertEqual(Gemini.best(m(["gemini-3.1-pro-preview", "gemini-3.8-flash", "gemini-3.6-flash", "gemini-3.5-flash-lite"])), "gemini-3.8-flash")
        XCTAssertEqual(Gemini.best(m(["gemini-3-flash-preview", "gemini-2.5-pro"])), "gemini-2.5-pro")   // stable first
        XCTAssertEqual(Gemini.best(m(["gemini-3-flash-preview"])), "gemini-3-flash-preview")

        // The list is read across pages, newest first, and only chat models are kept.
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeAPI.self]
        func model(_ id: String, _ methods: [String] = ["generateContent", "countTokens"]) -> JSON { ["name": "models/\(id)", "displayName": id.uppercased(), "supportedGenerationMethods": methods] }
        func page(_ models: [JSON], next: String?) -> (status: Int, body: String) {
            var b: JSON = ["models": models]; if let next { b["nextPageToken"] = next }
            return (200, String(decoding: try! JSONSerialization.data(withJSONObject: b), as: UTF8.self))
        }
        FakeAPI.replies = [page([model("gemini-3.6-flash"), model("gemini-embedding-001", ["embedContent"])], next: "p2"), page([model("gemini-3.8-flash"), model("gemini-3.8-live")], next: nil)]
        let list = try await Gemini.models(key: "list-test-\(UUID())", session: URLSession(configuration: c))
        XCTAssertEqual(list.map(\.id), ["gemini-3.8-flash", "gemini-3.6-flash"])
        XCTAssertEqual(list.first?.name, "GEMINI-3.8-FLASH")
        XCTAssertEqual(FakeAPI.requests.count, 2)
    }

    func testOldSettingsFilesStillLoad() throws {
        let c = try JSONDecoder().decode(Config.self, from: Data(#"{"provider": "gemini", "geminiModel": "gemini-3.6-flash"}"#.utf8))
        XCTAssertEqual(c.provider, .gemini)
        XCTAssertEqual(c.geminiModel, "gemini-3.6-flash")
        XCTAssertNil(try JSONDecoder().decode(Config.self, from: Data("{}".utf8)).geminiModel)
    }
}
