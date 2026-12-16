import XCTest
@testable import FluidActCore

/// Stands in for the Claude API: answers each request with the next scripted reply and keeps what was sent.
final class FakeAPI: URLProtocol {
    static var replies: [(status: Int, body: String)] = []
    static var requests: [(headers: [String: String], body: JSON)] = []
    static let lock = NSLock()

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        var data = Data()
        if let s = request.httpBodyStream {
            s.open()
            var buf = [UInt8](repeating: 0, count: 65536)
            while case let n = s.read(&buf, maxLength: buf.count), n > 0 { data.append(contentsOf: buf[0..<n]) }
        }
        let body = (try? JSONSerialization.jsonObject(with: data)) as? JSON ?? [:]
        let reply: (status: Int, body: String) = FakeAPI.lock.withLock {
            FakeAPI.requests.append((request.allHTTPHeaderFields ?? [:], body))
            return FakeAPI.replies.isEmpty ? (500, "{}") : FakeAPI.replies.removeFirst()
        }
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: reply.status, httpVersion: nil, headerFields: ["retry-after": "0"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(reply.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class ClaudeAPITests: XCTestCase {
    private var events: [String] = []
    private var calls: [String] = []
    private var finished: XCTestExpectation!
    private var onCall: () -> Void = {}

    override func setUp() { FakeAPI.replies = []; FakeAPI.requests = []; events = []; calls = []; onCall = {} }

    private func sse(_ blocks: [(start: JSON, deltas: [JSON])], stop: String) -> (status: Int, body: String) {
        var out: [JSON] = [["type": "message_start"]]
        for b in blocks {
            out.append(["type": "content_block_start", "content_block": b.start])
            out += b.deltas.map { ["type": "content_block_delta", "delta": $0] }
            out.append(["type": "content_block_stop"])
        }
        out += [["type": "message_delta", "delta": ["stop_reason": stop]], ["type": "message_stop"]]
        return (200, out.map { "event: x\ndata: " + String(decoding: try! JSONSerialization.data(withJSONObject: $0), as: UTF8.self) + "\n\n" }.joined())
    }
    private func text(_ parts: String...) -> (start: JSON, deltas: [JSON]) { (["type": "text", "text": ""], parts.map { ["type": "text_delta", "text": $0] }) }
    private func thinking(_ sig: String) -> (start: JSON, deltas: [JSON]) {
        (["type": "thinking", "thinking": "", "signature": ""], [["type": "signature_delta", "signature": sig]])
    }
    private func use(_ id: String, _ name: String, _ json: String...) -> (start: JSON, deltas: [JSON]) {
        (["type": "tool_use", "id": id, "name": name, "input": JSON()], json.map { ["type": "input_json_delta", "partial_json": $0] })
    }

    private func make(key: String? = "test-key") -> APIPlanner {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeAPI.self]
        return APIPlanner(ClaudeAPI(key: { key }, session: URLSession(configuration: c)), config: Config(), epoch: { 7 }, call: { name, args, e in
            self.calls.append("\(name) \(args["name"] ?? args["seconds"] ?? "") \(e)")
            self.onCall()
            return name == "screenshot" ? ToolResult(content: [["type": "image", "data": "QUJD", "mimeType": "image/jpeg"]]) : .text("did \(name)")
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
    private func messages(_ i: Int) -> [JSON] { FakeAPI.requests[i].body["messages"] as? [JSON] ?? [] }
    private func content(_ m: JSON) -> [JSON] { m["content"] as? [JSON] ?? [] }

    func testWarmConnectsWithoutKeyOrDataAndOnlyOnce() async throws {
        let api = make()
        api.warm(); api.warm()
        for _ in 0..<50 where FakeAPI.lock.withLock({ FakeAPI.requests.isEmpty }) { try await Task.sleep(nanoseconds: 20_000_000) }
        try await Task.sleep(nanoseconds: 100_000_000)
        let sent = FakeAPI.lock.withLock { FakeAPI.requests }
        XCTAssertEqual(sent.count, 1)
        XCTAssertNil(sent.first?.headers["x-api-key"])
        XCTAssertTrue(sent.first?.body.isEmpty ?? false)
    }

    func testToolLoopKeepsHistoryIntact() throws {
        FakeAPI.replies = [
            sse([thinking("sig1"), text("Open", "ing."), use("a", "open_app", "{\"na", "me\":\"Notes\"}"), use("b", "screenshot")], stop: "tool_use"),
            sse([text("Done.")], stop: "end_turn"), sse([text("Hi.")], stop: "end_turn"),
        ]
        let api = make()
        ask(api, "open notes")
        XCTAssertEqual(calls, ["open_app Notes 7", "screenshot  7"])
        XCTAssertEqual(events, ["Open", "ing.", "\n", "Done.", "END ok"])
        ask(api, "hello")

        XCTAssertEqual(FakeAPI.requests[0].headers["x-api-key"], "test-key")
        let body = FakeAPI.requests[0].body
        XCTAssertEqual(body["model"] as? String, "claude-opus-5-5")
        XCTAssertEqual(body["fallbacks"] as? String, "default")
        XCTAssertNil(body["tool_choice"])
        XCTAssertEqual((body["tools"] as? [JSON])?.count, Tools.definitions.count)

        let second = messages(1), third = messages(2)
        XCTAssertEqual(second.map { $0["role"] as? String }, ["user", "assistant", "user"])
        XCTAssertEqual(content(second[1])[0]["signature"] as? String, "sig1")
        XCTAssertEqual((content(second[1])[2]["input"] as? JSON)?["name"] as? String, "Notes")
        XCTAssertEqual(content(second[2]).map { $0["tool_use_id"] as? String }, ["a", "b"])
        let image = (content(second[2])[1]["content"] as? [JSON])?.first
        XCTAssertEqual((image?["source"] as? JSON)?["media_type"] as? String, "image/jpeg")
        // Earlier turns are sent back exactly as before.
        XCTAssertEqual(third.count, 5)
        XCTAssertTrue((Array(third.prefix(3)) as NSArray).isEqual(to: second))
    }

    func testStopRecordsToolResultsAndResumes() {
        FakeAPI.replies = [sse([use("a", "wait", "{\"seconds\":1}"), use("b", "look")], stop: "tool_use"), sse([text("Ok.")], stop: "end_turn")]
        let api = make()
        onCall = { api.stop() }
        ask(api, "go")
        XCTAssertEqual(events, ["END Stopped"])
        onCall = {}
        ask(api, "continue")
        XCTAssertEqual(calls, ["wait 1 7"])                    // the second action never ran
        XCTAssertEqual(events, ["END Stopped", "Ok.", "END ok"])
        let m = messages(1)
        XCTAssertEqual(content(m[2]).map { $0["is_error"] as? Bool }, [false, true])
        XCTAssertEqual(m.last?["role"] as? String, "user")
    }

    func testFailures() {
        let api = make()
        FakeAPI.replies = [(401, "{\"error\":{\"message\":\"invalid x-api-key\"}}")]
        ask(api, "one")
        XCTAssertTrue(events.last!.contains("didn't accept your API key"))
        FakeAPI.replies = [sse([text("partial")], stop: "refusal")]
        ask(api, "two")
        XCTAssertEqual(events.last, "END Claude declined this request.")
        // A busy server is tried again, and failed turns leave nothing behind.
        FakeAPI.replies = [(529, "{}"), sse([text("Hi.")], stop: "end_turn")]
        ask(api, "three")
        XCTAssertEqual(events.last, "END ok")
        XCTAssertEqual(messages(FakeAPI.requests.count - 1).count, 1)
        finished = nil
        ask(make(key: nil), "four")
        XCTAssertTrue(events.last!.contains("Add your Claude API key"))
    }

    func testCompactionAndFallback() {
        FakeAPI.replies = [
            sse([text("One.")], stop: "end_turn"),
            sse([(["type": "compaction"], [["type": "compaction_delta", "content": "summary"]]), text("Two.")], stop: "end_turn"),
            sse([thinking("old"), use("x", "click", "{}"), (["type": "fallback"], []), thinking("new"), text("Three.")], stop: "end_turn"),
            sse([text("Four.")], stop: "end_turn"),
        ]
        let api = make()
        ["1", "2", "3", "4"].forEach { ask(api, $0) }
        XCTAssertEqual(calls, [])                              // the abandoned model's action is ignored
        let m = messages(3)
        XCTAssertEqual(content(m[0]).first?["content"] as? String, "summary")
        XCTAssertEqual(m.count, 4)
        XCTAssertEqual(content(m[2]).map { $0["type"] as? String }, ["fallback", "thinking", "text"])
    }

    func testNewSettingsStartANewConversation() {
        FakeAPI.replies = [sse([text("A")], stop: "end_turn"), sse([text("B")], stop: "end_turn")]
        let api = make()
        ask(api, "one")
        var c = Config(); c.model = "haiku"
        api.update(c)
        ask(api, "two")
        XCTAssertEqual(messages(1).count, 1)
        XCTAssertEqual(FakeAPI.requests[1].body["model"] as? String, "claude-haiku-5-5")
        XCTAssertNil(FakeAPI.requests[1].body["fallbacks"])
    }
}
