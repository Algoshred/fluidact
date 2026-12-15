import Foundation

public struct Config: Codable {
    /// Folders where commands and coding agents may run.
    public var projectRoots: [String] = ["~/personal/projects"]
    public var model: String = "opus"
    public var effort: String = "low"
    public var codingAgent: String = "claude"
    /// Extra bundle identifiers Jarvis must never read or control.
    public var blockedApps: [String] = []

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        projectRoots = try c.decodeIfPresent([String].self, forKey: .projectRoots) ?? d.projectRoots
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        effort = try c.decodeIfPresent(String.self, forKey: .effort) ?? d.effort
        codingAgent = try c.decodeIfPresent(String.self, forKey: .codingAgent) ?? d.codingAgent
        blockedApps = try c.decodeIfPresent([String].self, forKey: .blockedApps) ?? d.blockedApps
    }

    /// Settings, logs and the tool socket. Tests point this elsewhere.
    public static var home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".jarvis")

    /// Loads ~/.jarvis/config.json, creating it on first run. A malformed file is an
    /// error: silently using defaults could drop the user's blocked apps.
    public static func load() throws -> Config {
        let fm = FileManager.default
        try fm.createDirectory(at: home, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let file = home.appendingPathComponent("config.json")
        if fm.fileExists(atPath: file.path) {
            return try JSONDecoder().decode(Config.self, from: Data(contentsOf: file))
        }
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let config = Config()
        try enc.encode(config).write(to: file)
        return config
    }
}

public struct JarvisError: LocalizedError {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

public enum Env {
    public static let path: String = {
        let home = NSHomeDirectory()
        let extra = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let current = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(String.init)
        var seen = Set<String>()
        return (current + extra).filter { seen.insert($0).inserted }.joined(separator: ":")
    }()

    /// Environment for child processes, without variables from an enclosing Claude Code session.
    public static func child() -> [String: String] {
        var env = ProcessInfo.processInfo.environment.filter {
            !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("JARVIS")
        }
        env["PATH"] = path
        return env
    }

    public static func find(_ binary: String) throws -> String {
        for dir in path.split(separator: ":") {
            let p = "\(dir)/\(binary)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        throw JarvisError("\(binary) is not installed or not on PATH")
    }
}
