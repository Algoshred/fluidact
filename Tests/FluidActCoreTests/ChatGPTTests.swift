import Security
import XCTest
@testable import FluidActCore

final class ChatGPTTests: XCTestCase {
    private var saved: ChatGPTAccount.Record?
    private var lock = ""
    private static let key = SecKeyCreateRandomKey([kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048] as CFDictionary, nil)!

    override func setUp() { FakeAPI.replies = []; FakeAPI.requests = []; saved = nil; lock = NSTemporaryDirectory() + UUID().uuidString }
    override func tearDown() { unlink(lock) }

    private var session: URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.protocolClasses = [FakeAPI.self]
        return URLSession(configuration: c)
    }
    private func account() -> ChatGPTAccount {
        ChatGPTAccount(session: session, load: { self.saved }, store: { self.saved = $0 }, lockPath: lock)
    }
    private func json(_ o: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: o), as: UTF8.self) }

    private var jwks: JSON {
        // PKCS#1: SEQUENCE { INTEGER n, INTEGER e }, for a 2048-bit key.
        let d = SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(ChatGPTTests.key)!, nil)! as Data
        return ["keys": [["kty": "RSA", "kid": "k", "n": ChatGPTAccount.base64URL(d.subdata(in: 9..<265)), "e": "AQAB"]]]
    }
    private func idToken(nonce: String, aud: String = "oaiapp_1", sub: String = "user1", exp: Double = 3600, alg: String = "RS256") -> String {
        let claims: JSON = ["iss": "https://auth.openai.com", "aud": aud, "sub": sub, "email": "a@b.c", "nonce": nonce, "exp": Date().timeIntervalSince1970 + exp]
        let head = [["alg": alg, "kid": "k"], claims].map { ChatGPTAccount.base64URL(Data(json($0).utf8)) }.joined(separator: ".")
        let sig = SecKeyCreateSignature(ChatGPTTests.key, .rsaSignatureMessagePKCS1v15SHA256, Data(head.utf8) as CFData, nil)! as Data
        return head + "." + ChatGPTAccount.base64URL(sig)
    }

    func testIDToken() throws {
        let keys = jwks["keys"] as! [JSON]
        func check(_ t: String) throws -> String { try IDToken.verify(t, keys: keys, issuer: "https://auth.openai.com", audience: "oaiapp_1", nonce: "n").subject }
        XCTAssertEqual(try check(idToken(nonce: "n")), "user1")
        for bad in [idToken(nonce: "x"), idToken(nonce: "n", aud: "other"), idToken(nonce: "n", exp: -600), idToken(nonce: "n", alg: "none"),
                    idToken(nonce: "n").replacingOccurrences(of: ".", with: ".A"), "a.b.c", ""] { XCTAssertThrowsError(try check(bad)) }
    }

    /// Plays the browser: follows the redirect with whatever the test wants to answer.
    private func browser(_ answer: @escaping ([String: String]) -> [String: String]) -> @Sendable (URL) -> Void {
        { url in
            let q = Dictionary(uniqueKeysWithValues: URLComponents(url: url, resolvingAgainstBaseURL: false)!.queryItems!.map { ($0.name, $0.value!) })
            let a = answer(q)
            Task {
                // Something else on this Mac knocking first must not end the sign-in.
                _ = try? await URLSession.shared.data(from: URL(string: q["redirect_uri"]! + "?code=evil&state=wrong")!)
                _ = try? await URLSession.shared.data(from: URL(string: q["redirect_uri"]! + "?" + ChatGPTAccount.form(a))!)
            }
        }
    }
    private func tokens(_ id: String, scope: String = "openid resource.invoke chatgpt.tokens.use.direct") -> (status: Int, body: String) {
        (200, json(["access_token": "at1", "refresh_token": "rt1", "id_token": id, "expires_in": 3600, "scope": scope]))
    }

    func testSignInThenAgain() async throws {
        var asked: [String: String] = [:]
        let open = browser { q in
            asked = q
            FakeAPI.replies = [self.tokens(self.idToken(nonce: q["nonce"]!)), (200, self.json(self.jwks))]
            return ["code": "c1", "state": q["state"]!, "client_id": "oaiapp_1"]
        }
        let a = account()
        let first = try await a.signIn(open: open)
        XCTAssertTrue(first)
        XCTAssertEqual(asked["client_id"], "dynamic_agent_client")
        XCTAssertEqual(asked["agent_name_hint"], "FluidAct")
        XCTAssertTrue(asked["redirect_uri"]!.hasPrefix("http://127.0.0.1:"))
        XCTAssertEqual(saved?.clientID, "oaiapp_1"); XCTAssertEqual(saved?.refreshToken, "rt1"); XCTAssertEqual(saved?.email, "a@b.c")
        let host = saved?.hostID
        let token = try await a.token()
        XCTAssertEqual(token, "at1")

        let again = try await a.signIn(open: browser { q in
            asked = q
            FakeAPI.replies = [self.tokens(self.idToken(nonce: q["nonce"]!)), (200, self.json(self.jwks))]
            return ["code": "c2", "state": q["state"]!]
        })
        XCTAssertFalse(again)
        XCTAssertEqual(asked["client_id"], "oaiapp_1")
        XCTAssertNil(asked["agent_name_hint"])
        XCTAssertNotNil(asked["id_token_hint"])
        XCTAssertEqual(asked["ext_agent_host_id"], host)
    }

    func testSignInRejections() async {
        func fails(_ text: String, _ reply: @escaping ([String: String]) -> [String: String]) async {
            do { _ = try await account().signIn(open: browser(reply)); XCTFail(text) }
            catch { XCTAssertTrue(error.localizedDescription.contains(text), error.localizedDescription) }
        }
        await fails("didn't allow") { ["error": "access_denied", "state": $0["state"]!] }
        await fails("didn't finish registering") { ["code": "c", "state": $0["state"]!] }
        await fails("could not be verified") { q in
            FakeAPI.replies = [self.tokens(self.idToken(nonce: "replayed")), (200, self.json(self.jwks))]
            return ["code": "c", "state": q["state"]!, "client_id": "oaiapp_1"]
        }
        XCTAssertNil(saved?.accessToken)
        // Signed in, but without permission to use the plan.
        saved = nil
        await fails("didn't allow FluidAct to use your ChatGPT plan") { q in
            FakeAPI.replies = [self.tokens(self.idToken(nonce: q["nonce"]!), scope: "openid email"), (200, self.json(self.jwks))]
            return ["code": "c", "state": q["state"]!, "client_id": "oaiapp_1"]
        }
        // A saved registration can't be taken over by another account.
        saved = .init(hostID: "h", clientID: "oaiapp_1", subject: "someone else")
        await fails("different ChatGPT account") { q in
            FakeAPI.replies = [self.tokens(self.idToken(nonce: q["nonce"]!)), (200, self.json(self.jwks))]
            return ["code": "c", "state": q["state"]!]
        }
    }

    func testCancelledSignIn() async {
        let a = account()
        let t = Task { try await a.signIn(open: { _ in }) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        t.cancel()
        do { _ = try await t.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }

    private func signedIn(expires: Double = 3600) {
        saved = .init(hostID: "h", clientID: "oaiapp_1", subject: "user1", accessToken: "old", refreshToken: "rt1", expires: Date().addingTimeInterval(expires), planAllowed: true)
    }

    func testRenewal() async throws {
        signedIn(expires: 60)
        FakeAPI.replies = [(200, json(["access_token": "new", "refresh_token": "rt2", "expires_in": 3600]))]
        let a = account()
        async let x = a.token(), y = a.token()      // must renew only once
        let both = try await [x, y]
        XCTAssertEqual(both, ["new", "new"])
        XCTAssertEqual(FakeAPI.requests.count, 1)
        XCTAssertEqual(saved?.refreshToken, "rt2")

        signedIn(expires: 60)
        FakeAPI.replies = [(503, "{}")]
        do { _ = try await a.token(); XCTFail() } catch {}
        XCTAssertEqual(saved?.refreshToken, "rt1")   // a temporary failure keeps the sign-in
        FakeAPI.replies = [(400, json(["error": "invalid_grant"]))]
        do { _ = try await a.token(); XCTFail() } catch { XCTAssertTrue((error as? TurnFailure)?.message.contains("has ended") == true) }
        XCTAssertNil(saved?.refreshToken); XCTAssertEqual(saved?.clientID, "oaiapp_1")
    }

    func testConversation() {
        signedIn()
        func sse(_ events: [JSON]) -> (status: Int, body: String) { (200, events.map { "data: \(json($0))\n\n" }.joined()) }
        func done(_ i: JSON) -> JSON { ["type": "response.output_item.done", "item": i] }
        let reasoning: JSON = ["type": "reasoning", "id": "rs", "encrypted_content": "xyz", "summary": [Any]()]
        FakeAPI.replies = [
            (200, json(["models": [["slug": "hidden", "visibility": "hide"], ["slug": "gpt-test", "visibility": "list"]]])),
            sse([["type": "response.output_text.delta", "delta": "Looking."], done(reasoning),
                 done(["type": "function_call", "call_id": "c1", "name": "screenshot", "namespace": "mac", "arguments": "{}"]),
                 done(["type": "function_call", "call_id": "c2", "name": "open_app", "namespace": "mac", "arguments": "{bad"]), ["type": "response.completed"]]),
            sse([["type": "response.output_text.delta", "delta": "Done."], done(["type": "message", "role": "assistant", "content": [Any]()]), ["type": "response.completed"]]),
            (429, json(["error": ["code": "subscription_sharing_usage_limit_exceeded", "message": "x"]])),
            sse([done(["type": "compaction", "encrypted_content": "s"]), done(["type": "message", "role": "assistant", "content": [Any]()]), ["type": "response.completed"]]),
            sse([["type": "response.completed"]]),
        ]
        var events: [String] = [], calls: [String] = [], finished: XCTestExpectation!
        let p = APIPlanner(ChatGPT(account: account(), session: session), config: Config(), epoch: { 1 }, call: { n, _, _ in
            calls.append(n)
            return ToolResult(content: [["type": "image", "data": "QUJD", "mimeType": "image/jpeg"]])
        }, onEvent: { e in
            switch e { case .text(let t): events.append(t); case .finished(let m): events.append("END \(m ?? "ok")"); finished.fulfill() }
        })
        func ask(_ t: String) { finished = expectation(description: t); p.send(t); wait(for: [finished], timeout: 10) }
        ask("what's on screen")
        XCTAssertEqual(events, ["Looking.", "\n", "Done.", "END ok"])
        XCTAssertEqual(calls, ["screenshot"])                // unreadable arguments are never acted on

        let first = FakeAPI.requests[1]
        XCTAssertEqual(first.headers["Authorization"] ?? first.headers["authorization"], "Bearer old")
        XCTAssertEqual(first.body["model"] as? String, "gpt-test")
        XCTAssertEqual(first.body["store"] as? Bool, false)
        XCTAssertEqual((first.body["tools"] as? [JSON])?.first?["type"] as? String, "namespace")
        let second = FakeAPI.requests[2].body["input"] as! [JSON]
        XCTAssertEqual(second.map { $0["type"] as? String }, ["message", "reasoning", "function_call", "function_call", "function_call_output", "function_call_output"])
        XCTAssertEqual(second[1]["encrypted_content"] as? String, "xyz")
        XCTAssertEqual((second[4]["output"] as? [JSON])?.first?["image_url"] as? String, "data:image/jpeg;base64,QUJD")

        ask("limit")
        XCTAssertTrue(events.last!.contains("usage limit"))
        XCTAssertEqual(FakeAPI.requests.count, 4)            // a plan limit isn't retried
        ask("long"); ask("next")
        XCTAssertEqual((FakeAPI.requests.last!.body["input"] as! [JSON]).map { $0["type"] as? String }, ["compaction", "message", "message"])
    }
}
