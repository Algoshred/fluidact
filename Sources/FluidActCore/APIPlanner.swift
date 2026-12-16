import Foundation

/// Talks to one provider's API: how history is written down, sent and read back.
protocol Wire {
    func user(_ text: String) -> JSON
    func results(_ r: [(id: String, result: ToolResult)]) -> [JSON]
    func request(_ config: Config, _ history: [JSON], onText: (String) -> Void) async throws -> Reply
    /// Opens the connection ahead of the request, so the request doesn't wait for it.
    func warm(_ config: Config) async
}

extension URLSession {
    /// Connects to a host with a request that carries no key or data, so a request soon after reuses the connection.
    func connect(_ url: String) async {
        var r = URLRequest(url: URL(string: url)!)
        r.httpMethod = "HEAD"
        r.timeoutInterval = 5
        _ = try? await data(for: r)
    }
}

struct Reply {
    /// What to add to the history, exactly as the provider wants it back.
    var items: [JSON]
    /// `arguments` is nil if they could not be read.
    var calls: [(id: String, name: String, arguments: JSON?)]
    /// The reply starts with a summary of everything before it, so older items needn't be sent again.
    var replacesHistory = false
}

struct TurnFailure: Error {
    let message: String
    /// Forget this turn: the provider would refuse it again, and the conversation could never continue.
    let undo: Bool
    init(_ message: String, undo: Bool) { self.message = message; self.undo = undo }
}

/// Runs the conversation and tool loop over a provider's API.
/// History only ever grows at the end, or loses a whole failed turn: providers tie the model's reasoning to everything before it.
public final class APIPlanner: Planner {
    static let maxRounds = 60

    private let wire: Wire
    private let epoch: () -> Int
    private let call: (String, JSON, Int) async -> ToolResult
    private let onEvent: (BrainEvent) -> Void

    private let lock = NSLock()
    private var config: Config
    private var turn: UUID?            // the turn whose events the app should see
    private var task: Task<Void, Never>?
    private var generation = 0         // changes when a new conversation starts
    /// Touched only by the running turn. Turns never overlap.
    private var history: [JSON] = []
    private var historyGeneration = 0

    convenience init(_ wire: Wire, config: Config, tools: Tools, onEvent: @escaping (BrainEvent) -> Void) {
        self.init(wire, config: config, epoch: { tools.currentEpoch }, call: { await tools.call($0, $1, epoch: $2) }, onEvent: onEvent)
    }

    init(_ wire: Wire, config: Config, epoch: @escaping () -> Int, call: @escaping (String, JSON, Int) async -> ToolResult,
         onEvent: @escaping (BrainEvent) -> Void) {
        self.wire = wire; self.config = config; self.epoch = epoch; self.call = call; self.onEvent = onEvent
    }

    // MARK: Planner

    public func prepare() {}

    private var warmed = Date.distantPast
    public func warm() {
        // Connections stay open for a while, so once is enough for a request that follows soon.
        let (go, config) = lock.withLock { () -> (Bool, Config) in
            defer { if Date().timeIntervalSince(warmed) > 20 { warmed = Date() } }
            return (Date().timeIntervalSince(warmed) > 20, self.config)
        }
        if go { Task.detached(priority: .userInitiated) { [wire] in await wire.warm(config) } }
    }
    public func close() { stop() }

    public func update(_ new: Config) {
        stop()
        lock.withLock { config = new; generation += 1 }
    }

    public func send(_ text: String) {
        let id = UUID(), e = epoch()
        lock.withLock {
            guard turn == nil else { return }
            turn = id
            let previous = task, config = config, generation = generation
            task = Task { [weak self] in
                await previous?.value          // a stopped turn may still be recording its tool results
                await self?.run(text, id, e, config, generation)
            }
        }
    }

    public func stop() {
        let wasBusy = lock.withLock { () -> Bool in
            task?.cancel()
            defer { turn = nil }
            return turn != nil
        }
        if wasBusy { onEvent(.finished(error: "Stopped")) }
    }

    private func show(_ text: String, _ id: UUID) {
        if lock.withLock({ turn == id }) { onEvent(.text(text)) }
    }
    private func finish(_ id: UUID, _ error: String?) {
        let mine = lock.withLock { () -> Bool in
            guard turn == id else { return false }
            turn = nil
            return true
        }
        if mine { onEvent(.finished(error: error)) }
    }

    // MARK: A turn

    private func run(_ text: String, _ id: UUID, _ e: Int, _ config: Config, _ generation: Int) async {
        guard !Task.isCancelled else { return }
        if historyGeneration != generation { history = []; historyGeneration = generation }
        var start = history.count
        history.append(wire.user(stamped(text)))
        do {
            for _ in 0..<APIPlanner.maxRounds {
                let reply = try await wire.request(config, history) { self.show($0, id) }
                try Task.checkCancellation()
                if reply.replacesHistory { history = []; start = 0 }
                history += reply.items
                if reply.calls.isEmpty { finish(id, nil); return }
                // Every tool call needs a result, even after a stop. One action at a time, in the order requested.
                var results: [(id: String, result: ToolResult)] = []
                for c in reply.calls {
                    if Task.isCancelled { results.append((c.id, .text("Stopped by the user", error: true))) }
                    else if let args = c.arguments { results.append((c.id, await call(c.name, args, e))) }
                    else { results.append((c.id, .text("The arguments were not valid JSON", error: true))) }
                }
                history += wire.results(results)
                try Task.checkCancellation()
                show("\n", id)
            }
            throw TurnFailure("This took too many steps, so I stopped.", undo: false)
        } catch {
            if (error as? TurnFailure)?.undo == true { history.removeSubrange(start...) }
            finish(id, (error as? TurnFailure)?.message ?? error.localizedDescription)
        }
    }
}

extension URLSession {
    static func forPlanning() -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120     // between bytes of a stream
        c.timeoutIntervalForResource = 1800
        return URLSession(configuration: c)
    }

    /// Opens a stream, trying again a few times if the server is busy. On failure returns the body instead.
    func stream(_ r: URLRequest) async throws -> (lines: AsyncLineSequence<URLSession.AsyncBytes>?, status: Int, body: Data) {
        var attempt = 0
        while true {
            let (bytes, response) = try await bytes(for: r)
            let http = response as? HTTPURLResponse, status = http?.statusCode ?? 0
            if status == 200 { return (bytes.lines, status, Data()) }
            var data = Data()
            for try await b in bytes { data.append(b); if data.count > 20_000 { break } }
            attempt += 1
            let wait = http?.value(forHTTPHeaderField: "retry-after").flatMap(Double.init) ?? Double(attempt * 2)
            // Reaching a plan limit is also a 429, and trying again would not help.
            let limit = String(decoding: data, as: UTF8.self).contains("usage_limit")
            guard [429, 500, 502, 503, 504, 529].contains(status), attempt < 3, wait <= 20, !limit else { return (nil, status, data) }
            try await Task.sleep(nanoseconds: UInt64(max(0, wait) * 1_000_000_000))
        }
    }
}
