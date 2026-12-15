import AppKit
import CryptoKit
import Network
import Security

/// Sign in with ChatGPT for open-source apps: https://developers.openai.com/siwc/token-sharing-open-source
/// One account at a time. Its tokens are kept in the login keychain and sent only to OpenAI.
public actor ChatGPTAccount {
    public static let shared = ChatGPTAccount()

    struct Record: Codable, Equatable {
        /// Identifies this Mac to OpenAI. Random; kept for good.
        var hostID: String
        /// Issued to this app for this account at the first sign-in, and reused afterwards.
        var clientID: String?
        var subject: String?
        var email: String?
        var idToken: String?
        var accessToken: String?
        var refreshToken: String?
        var expires: Date?
        var planAllowed = false
    }

    private let session: URLSession
    private let load: () -> Record?
    private let store: (Record) throws -> Void
    private let lockPath: String
    private var model: String?
    private var renewal: Task<String, Error>?

    static let auth = "https://auth.openai.com"
    static let resource = "https://api.openai.com/v1"
    static let planScope = "chatgpt.tokens.use.direct"
    static let callbackPath = "/auth/callback"

    init(session: URLSession = .forPlanning(), load: (() -> Record?)? = nil, store: ((Record) throws -> Void)? = nil, lockPath: String? = nil) {
        self.session = session
        self.load = load ?? { Keys.read(.chatgpt).flatMap { try? JSONDecoder().decode(Record.self, from: Data($0.utf8)) } }
        self.store = store ?? { try Keys.save(String(decoding: try JSONEncoder().encode($0), as: UTF8.self), for: .chatgpt) }
        self.lockPath = lockPath ?? Config.home.appendingPathComponent("chatgpt.lock").path
    }

    public struct Status: Equatable {
        public var email: String?
        public var signedIn: Bool
        /// An account has signed in here before, so it can sign in again without setting up.
        public var known: Bool
        public init(email: String?, signedIn: Bool, known: Bool) { self.email = email; self.signedIn = signedIn; self.known = known }
    }
    public func status() -> Status {
        let r = load()
        return Status(email: r?.email, signedIn: r?.refreshToken != nil && r?.planAllowed == true, known: r?.clientID != nil)
    }

    // MARK: Signing in

    /// Opens the browser and waits for the user to finish there. `new` ignores the account used before.
    /// Returns whether this registered a new account. Cancel the task to give up.
    public func signIn(new: Bool = false, open: @Sendable (URL) -> Void = { NSWorkspace.shared.open($0) }) async throws -> Bool {
        let old = load()
        let host = old?.hostID ?? "urn:uuid:" + UUID().uuidString.lowercased()
        let known = new ? nil : old.flatMap { $0.clientID == nil ? nil : $0 }
        if old == nil { try store(Record(hostID: host)) }
        let state = ChatGPTAccount.random(), nonce = ChatGPTAccount.random(), verifier = ChatGPTAccount.random()

        let server = try await Loopback.start(path: ChatGPTAccount.callbackPath, state: state)
        defer { server.stop() }
        let redirect = "http://127.0.0.1:\(server.port)\(ChatGPTAccount.callbackPath)"
        open(ChatGPTAccount.authorizeURL(known, host: host, redirect: redirect, state: state, nonce: nonce, verifier: verifier))

        guard let answer = try await server.answer(within: 600) else { throw FluidActError("Sign-in wasn't finished in the browser.") }
        if let error = answer["error"] {
            throw FluidActError(error == "access_denied" ? "You didn't allow FluidAct to use your ChatGPT plan, so nothing has changed." : "ChatGPT sign-in failed (\(error)).")
        }
        guard let code = answer["code"] else { throw FluidActError("ChatGPT sign-in came back without a code.") }
        let client: String
        if let expected = known?.clientID {
            guard answer["client_id"] == nil || answer["client_id"] == expected else { throw FluidActError("ChatGPT signed in a different app registration, so the result was rejected.") }
            client = expected
        } else {
            guard let issued = answer["client_id"], !issued.isEmpty, issued != "dynamic_agent_client" else { throw FluidActError("ChatGPT didn't finish registering FluidAct. Try again.") }
            client = issued
            // If the next step fails, the next try reuses this registration instead of adding another.
            if old?.clientID == nil { try store(Record(hostID: host, clientID: issued)) }
        }
        let (status, t) = try await post("/api/accounts/oauth/token", [
            "grant_type": "authorization_code", "client_id": client, "code": code, "code_verifier": verifier,
            "redirect_uri": redirect, "resource": ChatGPTAccount.resource])
        guard status == 200, let id = t["id_token"] as? String else { throw FluidActError("ChatGPT sign-in failed (\(ChatGPTAccount.code(t) ?? "error \(status)")). Try again.") }
        let (_, keys) = try await get(ChatGPTAccount.auth + "/.well-known/jwks.json")
        let claims = try IDToken.verify(id, keys: keys["keys"] as? [JSON] ?? [], issuer: ChatGPTAccount.auth, audience: client, nonce: nonce)
        if let before = known?.subject, before != claims.subject {
            throw FluidActError("That is a different ChatGPT account. Choose Use Another Account to switch.")
        }
        var r = Record(hostID: host, clientID: client, subject: claims.subject, email: claims.email, idToken: id)
        ChatGPTAccount.apply(t, to: &r)
        try store(r)
        model = nil
        guard r.planAllowed, r.accessToken != nil, r.refreshToken != nil else {
            throw FluidActError("You signed in, but didn't allow FluidAct to use your ChatGPT plan. Sign in again to allow it, or use an API key.")
        }
        return known == nil
    }

    /// Ends the session at OpenAI and forgets the tokens. Returns false if OpenAI could not be told.
    public func signOut() async -> Bool {
        guard var r = load() else { return true }
        renewal?.cancel(); renewal = nil
        var told = true
        if let token = r.refreshToken, let client = r.clientID {
            told = (try? await post("/api/accounts/oauth/revoke", ["token": token, "token_type_hint": "refresh_token", "client_id": client]))?.status == 200
        }
        r.accessToken = nil; r.refreshToken = nil; r.idToken = nil; r.expires = nil; r.planAllowed = false
        try? store(r)
        model = nil
        return told
    }

    static func authorizeURL(_ known: Record?, host: String, redirect: String, state: String, nonce: String, verifier: String) -> URL {
        var q = [
            "client_id": known?.clientID ?? "dynamic_agent_client", "ext_agent_host_id": host, "response_type": "code", "redirect_uri": redirect,
            "scope": "openid profile email offline_access resource.invoke " + planScope, "resource": resource, "state": state, "nonce": nonce,
            "code_challenge_method": "S256", "code_challenge": base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))),
        ]
        if known == nil { q["agent_name_hint"] = "FluidAct" }
        q["id_token_hint"] = known?.idToken
        q["login_hint"] = known?.email
        return URL(string: auth + "/api/accounts/authorize?" + form(q))!
    }

    // MARK: Tokens

    /// A token that works now. Renewals are never run twice at once: each one replaces the refresh token.
    func token(renew: Bool = false) async throws -> String {
        if let renewal { return try await renewal.value }
        guard let r = load(), r.planAllowed, let token = r.accessToken else { throw ChatGPTAccount.signInAgain }
        if !renew, let e = r.expires, e.timeIntervalSinceNow > 300 { return token }
        let task = Task { try await self.renewed(replacing: token) }
        renewal = task
        defer { renewal = nil }
        return try await task.value
    }

    private static let signInAgain = TurnFailure("Sign in with ChatGPT first: open Settings > AI.", undo: true)

    private func renewed(replacing old: String) async throws -> String {
        // Another copy of FluidAct, such as --ask, may be renewing too.
        let fd = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        defer { if fd >= 0 { close(fd) } }
        for _ in 0..<100 where fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) != 0 { try await Task.sleep(nanoseconds: 100_000_000) }
        guard var r = load(), let refresh = r.refreshToken, let client = r.clientID else { throw ChatGPTAccount.signInAgain }
        if let now = r.accessToken, now != old, let e = r.expires, e.timeIntervalSinceNow > 300 { return now }
        let (status, t) = try await post("/api/accounts/oauth/token", [
            "grant_type": "refresh_token", "client_id": client, "refresh_token": refresh, "resource": ChatGPTAccount.resource])
        if status == 200 {
            ChatGPTAccount.apply(t, to: &r)
            try store(r)
            guard let token = r.accessToken, r.planAllowed else { throw ChatGPTAccount.signInAgain }
            return token
        }
        let dead = ["invalid_grant", "invalid_refresh_token", "token_expired", "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"]
        if let code = ChatGPTAccount.code(t), dead.contains(code) {
            r.accessToken = nil; r.refreshToken = nil; r.expires = nil
            try store(r)
            throw TurnFailure("Your ChatGPT sign-in has ended. Open Settings > AI and sign in again.", undo: true)
        }
        throw TurnFailure("Could not renew your ChatGPT sign-in. Try again in a moment.", undo: false)
    }

    private static func apply(_ t: JSON, to r: inout Record) {
        r.accessToken = t["access_token"] as? String
        if let new = t["refresh_token"] as? String { r.refreshToken = new }
        r.expires = Date().addingTimeInterval((t["expires_in"] as? NSNumber)?.doubleValue ?? 3600)
        // Omitted on renewal means unchanged.
        if let scope = t["scope"] as? String { r.planAllowed = scope.split(separator: " ").contains(Substring(planScope)) }
    }

    /// The models OpenAI offers this account, best first.
    public func models() async throws -> [(slug: String, name: String)] { try await models(try await token()) }

    private func models(_ token: String) async throws -> [(slug: String, name: String)] {
        let (status, body) = try await get(ChatGPTAccount.resource + "/models", token: token)
        guard status == 200 else { throw ChatGPT.failure(status, body) }
        return (body["models"] as? [JSON] ?? []).compactMap { m in
            guard m["visibility"] as? String == "list", let slug = m["slug"] as? String else { return nil }
            return (slug, m["display_name"] as? String ?? slug)
        }
    }

    /// The first model OpenAI lists for this account.
    func defaultModel(_ token: String) async throws -> String {
        if let model { return model }
        guard let first = try await models(token).first?.slug else { throw TurnFailure("ChatGPT listed no models for this account.", undo: true) }
        model = first
        return first
    }

    // MARK: Requests

    private static func random() -> String {
        var b = [UInt8](repeating: 0, count: 32)
        precondition(SecRandomCopyBytes(kSecRandomDefault, b.count, &b) == errSecSuccess)
        return base64URL(Data(b))
    }
    static func base64URL(_ d: Data) -> String {
        d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    static func form(_ fields: [String: String]) -> String {
        var plain = CharacterSet.alphanumerics.intersection(CharacterSet(charactersIn: "\u{0}"..."\u{7f}"))
        plain.insert(charactersIn: "-._~")
        return fields.sorted { $0.key < $1.key }.map { "\($0)=\($1.addingPercentEncoding(withAllowedCharacters: plain) ?? "")" }.joined(separator: "&")
    }
    /// The error's code, whichever shape it came in.
    private static func code(_ t: JSON) -> String? { t["error"] as? String ?? (t["error"] as? JSON)?["code"] as? String ?? t["code"] as? String }

    private func post(_ path: String, _ fields: [String: String]) async throws -> (status: Int, body: JSON) {
        var r = URLRequest(url: URL(string: ChatGPTAccount.auth + path)!)
        r.httpMethod = "POST"
        r.httpBody = Data(ChatGPTAccount.form(fields).utf8)
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "content-type")
        return try await fetch(r)
    }
    private func get(_ url: String, token: String? = nil) async throws -> (status: Int, body: JSON) {
        var r = URLRequest(url: URL(string: url)!)
        if let token { r.setValue("Bearer " + token, forHTTPHeaderField: "authorization") }
        return try await fetch(r)
    }
    private func fetch(_ r: URLRequest) async throws -> (status: Int, body: JSON) {
        let (data, response) = try await session.data(for: r)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, (try? JSONSerialization.jsonObject(with: data)) as? JSON ?? [:])
    }
}

/// Checks that an ID token really came from OpenAI, for this app and this sign-in.
enum IDToken {
    static func verify(_ token: String, keys: [JSON], issuer: String, audience: String, nonce: String, now: Date = Date()) throws -> (subject: String, email: String?) {
        let bad = FluidActError("ChatGPT's sign-in reply could not be verified, so it was rejected.")
        let parts = token.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 3, let h = decode(parts[0]), let p = decode(parts[1]), let signature = decode(parts[2]),
              let header = (try? JSONSerialization.jsonObject(with: h)) as? JSON, let claims = (try? JSONSerialization.jsonObject(with: p)) as? JSON,
              header["alg"] as? String == "RS256", let kid = header["kid"] as? String,
              let jwk = keys.first(where: { $0["kid"] as? String == kid && $0["kty"] as? String == "RSA" }),
              let n = (jwk["n"] as? String).flatMap(decode), let e = (jwk["e"] as? String).flatMap(decode), let key = rsa(n, e),
              SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data("\(parts[0]).\(parts[1])".utf8) as CFData, signature as CFData, nil)
        else { throw bad }
        let audiences = claims["aud"] as? [String] ?? [claims["aud"] as? String].compactMap { $0 }
        guard claims["iss"] as? String == issuer, audiences.contains(audience), claims["nonce"] as? String == nonce,
              let exp = (claims["exp"] as? NSNumber)?.doubleValue, exp > now.timeIntervalSince1970 - 60,
              claims["azp"] == nil || claims["azp"] as? String == audience,
              let subject = claims["sub"] as? String, !subject.isEmpty else { throw bad }
        return (subject, claims["email"] as? String)
    }

    static func decode(_ s: String) -> Data? {
        let b = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        return Data(base64Encoded: b + String(repeating: "=", count: (4 - b.count % 4) % 4))
    }

    private static func rsa(_ n: Data, _ e: Data) -> SecKey? {
        func der(_ tag: UInt8, _ body: Data) -> Data {
            var size = [UInt8](), c = body.count
            if c < 128 { size = [UInt8(c)] } else {
                while c > 0 { size.insert(UInt8(c & 0xff), at: 0); c >>= 8 }
                size.insert(0x80 | UInt8(size.count), at: 0)
            }
            return Data([tag] + size) + body
        }
        func integer(_ d: Data) -> Data { der(2, (d.first ?? 0) >= 0x80 ? Data([0]) + d : d) }
        return SecKeyCreateWithData(der(0x30, integer(n) + integer(e)) as CFData,
                                    [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic] as CFDictionary, nil)
    }
}

/// Receives the browser's redirect. Reachable only from this Mac, and only while signing in.
final class Loopback {
    let port: UInt16
    private let listener: NWListener
    private let answers: AsyncStream<[String: String]>

    private init(_ listener: NWListener, _ port: UInt16, _ answers: AsyncStream<[String: String]>) {
        self.listener = listener; self.port = port; self.answers = answers
    }

    static func start(path: String, state: String) async throws -> Loopback {
        let p = NWParameters.tcp
        p.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: p), queue = DispatchQueue(label: "fluidact.signin")
        let (answers, found) = AsyncStream.makeStream(of: [String: String].self)
        listener.newConnectionHandler = { c in
            c.start(queue: queue)
            queue.asyncAfter(deadline: .now() + 10) { c.cancel() }
            receive(c, Data(), path: path, state: state) { found.yield($0) }
        }
        let port: UInt16 = try await withCheckedThrowingContinuation { k in
            // Called on `queue` only. Clearing the handler keeps the continuation from being used twice.
            listener.stateUpdateHandler = { [weak listener] s in
                let done: Result<UInt16, Error>
                switch s {
                case .ready: done = .success(listener?.port?.rawValue ?? 0)
                case .failed(let e), .waiting(let e): done = .failure(e)
                case .cancelled: done = .failure(CancellationError())
                default: return
                }
                listener?.stateUpdateHandler = nil
                k.resume(with: done)
            }
            listener.start(queue: queue)
        }
        return Loopback(listener, port, answers)
    }

    private static func receive(_ c: NWConnection, _ sofar: Data, path: String, state: String, _ found: @escaping ([String: String]) -> Void) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 16384) { data, _, ended, error in
            let all = sofar + (data ?? Data())
            guard let end = all.range(of: Data("\r\n".utf8)) else {
                if ended || error != nil || all.count > 16384 { c.cancel() } else { receive(c, all, path: path, state: state, found) }
                return
            }
            let answer = parse(String(decoding: all[..<end.lowerBound], as: UTF8.self), path: path, state: state)
            let text = answer == nil ? "Not found" : "You can close this tab and go back to FluidAct."
            let html = "<!doctype html><meta charset=utf-8><title>FluidAct</title><body style='font:18px system-ui;text-align:center;margin-top:20vh'>\(text)"
            let reply = "HTTP/1.1 \(answer == nil ? "404 Not Found" : "200 OK")\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(html.utf8.count)\r\nCache-Control: no-store\r\nReferrer-Policy: no-referrer\r\nConnection: close\r\n\r\n\(html)"
            c.send(content: Data(reply.utf8), isComplete: true, completion: .contentProcessed { _ in
                c.cancel()
                if let answer { found(answer) }
            })
        }
    }

    /// The redirect's parameters, or nil if this isn't the answer to our own request.
    static func parse(_ line: String, path: String, state: String) -> [String: String]? {
        let parts = line.split(separator: " ")
        guard parts.count == 3, parts[0] == "GET",
              let u = URLComponents(string: "http://127.0.0.1" + parts[1].replacingOccurrences(of: "+", with: "%20")), u.path == path else { return nil }
        var q: [String: String] = [:]
        for item in u.queryItems ?? [] {
            guard q[item.name] == nil else { return nil }
            q[item.name] = item.value ?? ""
        }
        return q["state"] == state ? q : nil
    }

    /// Nil if nothing came in time.
    func answer(within seconds: Double) async throws -> [String: String]? {
        let answers = answers
        let first = await withTaskGroup(of: [String: String]?.self) { g in
            g.addTask { for await a in answers { return a }; return nil }
            g.addTask { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); return nil }
            defer { g.cancelAll() }
            return await g.next() ?? nil
        }
        try Task.checkCancellation()
        return first
    }

    func stop() { listener.cancel() }
}
