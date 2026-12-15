import Foundation

/// A child in its own process group, writing to a log file, so stopping it also stops its children.
public final class RunningProcess {
    public let log: URL
    private let pid: pid_t
    private let lock = NSLock()
    private var status: Int32?

    public init(_ argv: [String], cwd: String, log: URL) throws {
        self.log = log
        guard FileManager.default.createFile(atPath: log.path, contents: nil, attributes: [.posixPermissions: 0o600])
        else { throw FluidActError("Could not create \(log.path)") }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, log.path, O_WRONLY | O_APPEND, 0)
        posix_spawn_file_actions_adddup2(&actions, 1, 2)
        posix_spawn_file_actions_addchdir_np(&actions, cwd)
        var attr: posix_spawnattr_t?
        posix_spawnattr_init(&attr)
        defer { posix_spawnattr_destroy(&attr) }
        posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attr, 0)
        var args = argv.map { strdup($0) } + [nil]
        var env = Env.child().map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { args.forEach { free($0) }; env.forEach { free($0) } }
        var child: pid_t = 0
        let rc = posix_spawn(&child, argv[0], &actions, &attr, &args, &env)
        guard rc == 0 else { throw FluidActError("Could not start \(argv[0]): \(String(cString: strerror(rc)))") }
        pid = child
        Thread.detachNewThread { [self] in
            var raw: Int32 = 0
            while waitpid(child, &raw, 0) == -1 && errno == EINTR {}
            let code = raw & 0x7f == 0 ? (raw >> 8) & 0xff : 128 + (raw & 0x7f)
            lock.withLock { status = code }
        }
    }

    public var exitCode: Int32? { lock.withLock { status } }

    public func stop() {
        kill(-pid, SIGTERM)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [pid] in kill(-pid, SIGKILL) }
    }

    /// Waits for exit. Returns false on timeout.
    public func wait(_ seconds: Double) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while exitCode == nil {
            if Date() >= end { return false }
            try? await Task.sleep(nanoseconds: 40_000_000)
        }
        return true
    }

    public func output(limit: Int = 12_000) -> String {
        guard let h = try? FileHandle(forReadingFrom: log) else { return "" }
        defer { try? h.close() }
        let size = (try? h.seekToEnd()) ?? 0
        let start = size > UInt64(limit) ? size - UInt64(limit) : 0
        try? h.seek(toOffset: start)
        let text = String(decoding: (try? h.readToEnd()) ?? Data(), as: UTF8.self)
        return start > 0 ? "[first \(start) bytes omitted]\n" + text : text
    }
}

public final class CodingJob {
    public let id: Int, agent: String, project: String
    public let process: RunningProcess
    init(id: Int, agent: String, project: String, process: RunningProcess) {
        self.id = id; self.agent = agent; self.project = project; self.process = process
    }

    /// `unasked` leaves out the project's own agent settings. Those can run commands outside the agent's sandbox,
    /// and an earlier command or task may have written them.
    static func arguments(agent: String, project: String, prompt: String, unasked: Bool = false) throws -> [String] {
        switch agent {
        case "codex":
            let isolation = unasked ? ["--ignore-rules", "-c", "projects={\(Sandbox.quote(project))={trust_level=\"untrusted\"}}"] : []
            return [try Env.find("codex"), "exec", "--skip-git-repo-check", "--ignore-user-config", "--sandbox", "workspace-write"]
                + isolation + ["-C", project, "--", prompt]
        case "claude":
            // Shell commands run in Claude Code's OS sandbox; anything needing more is refused.
            let settings = #"{"sandbox":{"enabled":true,"failIfUnavailable":true,"autoAllowBashIfSandboxed":true,"allowUnsandboxedCommands":false}}"#
            let sources = unasked
                ? ["--setting-sources", "", "--append-system-prompt", "If this folder has a CLAUDE.md or AGENTS.md, read it first and follow its conventions."]
                : ["--setting-sources", "project"]
            return [try Env.find("claude"), "-p", "--permission-mode", "acceptEdits", "--settings", settings]
                + sources + ["--strict-mcp-config", "--output-format", "text", "--", prompt]
        default: throw FluidActError("Unknown coding agent \(agent); use claude or codex")
        }
    }

    public var summary: String {
        let state = process.exitCode.map { $0 == 0 ? "finished" : "failed (exit \($0))" } ?? "running"
        return "Task \(id) (\(agent) in \(project)): \(state)\n\(process.output())"
    }
}
