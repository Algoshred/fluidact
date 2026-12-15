import Foundation

func writeAll(_ fd: Int32, _ data: Data) -> Bool {
    data.withUnsafeBytes { buf in
        var off = 0
        while off < buf.count {
            let n = write(fd, buf.baseAddress! + off, buf.count - off)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { return false }
            off += n
        }
        return true
    }
}

private func address(_ path: String) throws -> sockaddr_un {
    var a = sockaddr_un()
    a.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(path.utf8) + [0]
    guard bytes.count <= MemoryLayout.size(ofValue: a.sun_path) else { throw FluidActError("Socket path is too long") }
    withUnsafeMutableBytes(of: &a.sun_path) { $0.copyBytes(from: bytes) }
    return a
}

private func withAddress<T>(_ path: String, _ f: (UnsafePointer<sockaddr>, socklen_t) -> T) throws -> T {
    var a = try address(path)
    return withUnsafePointer(to: &a) {
        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { f($0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
    }
}

/// Serves FluidAct's tools over MCP on a private Unix socket. The planner reaches it through `runBridge`.
public final class MCPServer {
    public let path: String
    public let token = UUID().uuidString + UUID().uuidString
    private let tools: Tools
    private let fd: Int32

    public init(tools: Tools) throws {
        self.tools = tools
        signal(SIGPIPE, SIG_IGN)
        let dir = Config.home.appendingPathComponent("run")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        path = dir.appendingPathComponent("\(getpid()).sock").path
        unlink(path)
        fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, try withAddress(path, { bind(fd, $0, $1) }) == 0, chmod(path, 0o600) == 0, listen(fd, 4) == 0
        else { throw FluidActError("Could not open the tool socket: \(String(cString: strerror(errno)))") }
        Thread.detachNewThread { [self] in
            while true {
                let client = accept(fd, nil, nil)
                if client < 0 { if errno == EINTR { continue }; return }
                Thread.detachNewThread { self.serve(client) }
            }
        }
    }

    public func close() { Darwin.close(fd); unlink(path) }

    private func serve(_ client: Int32) {
        let handle = FileHandle(fileDescriptor: client, closeOnDealloc: true)
        let writeLock = NSLock()
        let reply: (JSON) -> Void = { message in
            guard var d = try? JSONSerialization.data(withJSONObject: message) else { return }
            d.append(10)
            writeLock.withLock { _ = writeAll(handle.fileDescriptor, d) }
        }
        var buffer = Data(), authed = false
        var chain: Task<Void, Never>?
        while true {
            let data = handle.availableData
            if data.isEmpty { return }
            buffer.append(data)
            while let nl = buffer.firstIndex(of: 10) {
                let line = Data(buffer[buffer.startIndex..<nl])
                buffer = Data(buffer[buffer.index(after: nl)...])
                if !authed {
                    guard String(decoding: line, as: UTF8.self) == token else { return }
                    authed = true
                    continue
                }
                guard let m = (try? JSONSerialization.jsonObject(with: line)) as? JSON, let id = m["id"], let method = m["method"] as? String else { continue }
                let params = m["params"] as? JSON ?? [:]
                if method == "tools/call" {
                    // One action at a time, in the order requested.
                    let epoch = tools.currentEpoch, previous = chain
                    chain = Task { [tools] in
                        await previous?.value
                        let r = await tools.call(params["name"] as? String ?? "", params["arguments"] as? JSON ?? [:], epoch: epoch)
                        reply(["jsonrpc": "2.0", "id": id, "result": ["content": r.content, "isError": r.isError] as JSON])
                    }
                } else {
                    reply(MCPServer.respond(method, params, id: id))
                }
            }
        }
    }

    static func respond(_ method: String, _ params: JSON, id: Any) -> JSON {
        var out: JSON = ["jsonrpc": "2.0", "id": id]
        switch method {
        case "initialize":
            out["result"] = ["protocolVersion": params["protocolVersion"] ?? "2025-06-18", "capabilities": ["tools": JSON()],
                             "serverInfo": ["name": "fluidact", "version": "0.1.0"]] as JSON
        case "tools/list": out["result"] = ["tools": Tools.definitions]
        case "ping": out["result"] = JSON()
        default: out["error"] = ["code": -32601, "message": "Unknown method \(method)"] as JSON
        }
        return out
    }
}

/// `FluidAct --mcp-bridge <socket>`: copies stdio to the running app.
public func runBridge(_ path: String) -> Never {
    signal(SIGPIPE, SIG_IGN)
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0, let token = ProcessInfo.processInfo.environment["FLUIDACT_TOKEN"],
          (try? withAddress(path, { connect(fd, $0, $1) })) == 0, writeAll(fd, Data((token + "\n").utf8)) else { exit(1) }
    func pump(_ from: Int32, _ to: Int32) {
        var buf = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = read(from, &buf, buf.count)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 || !writeAll(to, Data(buf[0..<n])) { exit(0) }
        }
    }
    Thread.detachNewThread { pump(0, fd) }
    pump(fd, 1)
    exit(0)
}
