import Foundation

public struct Config: Codable {
    /// What the user calls the assistant; nil until they choose.
    public var assistantName: String?
    /// Listen for "Hey <name>" while idle.
    public var wakeWord = false
    /// The user has answered the offer to set up the wake phrase.
    public var wakeAsked = false
    /// How recognition heard the user say the wake phrase, when that differs from the spelling.
    public var wakePhrases: [String] = []
    /// What turns requests into text: "apple" or "whisper".
    public var recognizer = Recognizer.apple
    /// Which Whisper model to use. Names ending in ".en" know only English.
    public var whisperModel = "small"
    /// Folders where commands and coding agents may run.
    public var projectRoots: [String] = []
    /// Which AI plans the work; nil until the user chooses. API keys are in the keychain, not here.
    public var provider: Provider?
    /// The Claude model.
    public var model: String = "opus"
    /// The model for ChatGPT plans; nil for the first one OpenAI lists for the account.
    public var chatgptModel: String?
    /// The Gemini model; nil for the newest stable Flash model the key can use.
    public var geminiModel: String?
    public var effort: String = "low"
    public var codingAgent: String = "claude"
    /// Extra bundle identifiers FluidAct must never read or control.
    public var blockedApps: [String] = []
    /// Run routine actions without asking. Has no effect until the user has also confirmed it in the panel.
    public var yoloMode = false
    /// How much YOLO mode lets run without asking.
    public var yoloLevel: YoloLevel = .routine
    /// Keep short notes between conversations, so familiar tasks take fewer steps. See Memory.swift.
    public var memory = true
    /// Stop listening for the wake phrase after this many minutes without mouse or keyboard use; 0 never stops.
    public var wakeAwayMinutes = 5
    /// Stop listening while another app uses the microphone, such as during a call.
    public var wakePausesForCalls = true
    /// Stop listening while the Mac runs on battery.
    public var wakePausesOnBattery = false

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Config()
        assistantName = try c.decodeIfPresent(String.self, forKey: .assistantName).flatMap(Config.cleanName)
        wakeWord = try c.decodeIfPresent(Bool.self, forKey: .wakeWord) ?? d.wakeWord
        wakeAsked = try c.decodeIfPresent(Bool.self, forKey: .wakeAsked) ?? d.wakeAsked
        wakePhrases = try c.decodeIfPresent([String].self, forKey: .wakePhrases) ?? d.wakePhrases
        if let name = try c.decodeIfPresent(String.self, forKey: .recognizer) {
            guard let known = Recognizer(rawValue: name) else { throw FluidActError("recognizer in config.json must be “apple” or “whisper”, not “\(name)”") }
            recognizer = known
        }
        whisperModel = try c.decodeIfPresent(String.self, forKey: .whisperModel) ?? d.whisperModel
        projectRoots = try c.decodeIfPresent([String].self, forKey: .projectRoots) ?? d.projectRoots
        if let name = try c.decodeIfPresent(String.self, forKey: .provider) {
            guard let known = Provider(rawValue: name) else { throw FluidActError("provider in config.json must be “chatgpt”, “anthropic”, “gemini” or “claude-code”, not “\(name)”") }
            provider = known
        }
        chatgptModel = try c.decodeIfPresent(String.self, forKey: .chatgptModel)
        geminiModel = try c.decodeIfPresent(String.self, forKey: .geminiModel)
        model = try c.decodeIfPresent(String.self, forKey: .model) ?? d.model
        effort = try c.decodeIfPresent(String.self, forKey: .effort) ?? d.effort
        codingAgent = try c.decodeIfPresent(String.self, forKey: .codingAgent) ?? d.codingAgent
        blockedApps = try c.decodeIfPresent([String].self, forKey: .blockedApps) ?? d.blockedApps
        yoloMode = try c.decodeIfPresent(Bool.self, forKey: .yoloMode) ?? d.yoloMode
        if let name = try c.decodeIfPresent(String.self, forKey: .yoloLevel) {
            guard let known = YoloLevel(rawValue: name) else { throw FluidActError("yoloLevel in config.json must be “routine” or “everything”, not “\(name)”") }
            yoloLevel = known
        }
        memory = try c.decodeIfPresent(Bool.self, forKey: .memory) ?? d.memory
        wakeAwayMinutes = max(0, try c.decodeIfPresent(Int.self, forKey: .wakeAwayMinutes) ?? d.wakeAwayMinutes)
        wakePausesForCalls = try c.decodeIfPresent(Bool.self, forKey: .wakePausesForCalls) ?? d.wakePausesForCalls
        wakePausesOnBattery = try c.decodeIfPresent(Bool.self, forKey: .wakePausesOnBattery) ?? d.wakePausesOnBattery
    }

    /// The user clicked Turn On in the panel. Kept outside config.json, so writing that file is not enough to turn YOLO mode on.
    public static var yoloConfirmed: Bool {
        get { UserDefaults.standard.bool(forKey: "yoloConfirmed") }
        set { UserDefaults.standard.set(newValue, forKey: "yoloConfirmed") }
    }
    public func yoloActive(confirmed: Bool = Config.yoloConfirmed) -> Bool { yoloMode && confirmed }

    /// Settings, logs and the tool socket. Tests point this elsewhere.
    public static var home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".fluidact")

    /// Loads ~/.fluidact/config.json, creating it on first run. A malformed file is an
    /// error: silently using defaults could drop the user's blocked apps.
    public static func load() throws -> Config {
        let fm = FileManager.default
        try fm.createDirectory(at: home, withIntermediateDirectories: true,
                               attributes: [.posixPermissions: 0o700])
        let file = home.appendingPathComponent("config.json")
        if fm.fileExists(atPath: file.path) {
            return try JSONDecoder().decode(Config.self, from: Data(contentsOf: file))
        }
        let config = Config()
        try config.save()
        return config
    }

    public func save() throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try enc.encode(self).write(to: Config.home.appendingPathComponent("config.json"), options: .atomic)
    }

    /// Why a folder is too broad or too sensitive to work in, or nil if it is fine.
    public static func problem(withProjectFolder path: String) -> String? {
        let p = Policy.resolve(path), home = Policy.resolve(NSHomeDirectory())
        var isFolder: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &isFolder), isFolder.boolValue else { return "That folder doesn't exist." }
        if p == "/" || (home + "/").hasPrefix(p + "/") { return "That folder contains your whole home folder. Choose one inside it." }
        guard p.hasPrefix(home + "/") || p.hasPrefix("/Volumes/") else { return "Choose a folder inside your home folder or on another drive." }
        let parts = p.hasPrefix(home + "/") ? p.dropFirst(home.count + 1).split(separator: "/") : []
        if parts.first?.lowercased() == "library" || parts.contains(where: { $0.hasPrefix(".") }) { return "That folder holds settings or private data. Choose a project folder." }
        return nil
    }

    public static let defaultName = "Fia"
    public var name: String { assistantName ?? Config.defaultName }

    /// Keeps letters, digits, spaces, hyphens and apostrophes. The name goes into the planner's instructions,
    /// so it must not be able to carry any of its own. Returns nil if nothing usable is left.
    public static func cleanName(_ raw: String) -> String? {
        let kept = raw.unicodeScalars.filter { $0.properties.isAlphabetic || $0.properties.generalCategory == .decimalNumber
            || $0.properties.generalCategory == .nonspacingMark || $0.properties.generalCategory == .spacingMark || " -'’".unicodeScalars.contains($0) }
        let name = String(String.UnicodeScalarView(kept)).split(separator: " ").prefix(3).joined(separator: " ")
        return name.contains(where: \.isLetter) ? String(name.prefix(24)) : nil
    }
}

public struct FluidActError: LocalizedError {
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
            !$0.key.hasPrefix("CLAUDE") && !$0.key.hasPrefix("FLUIDACT")
        }
        env["PATH"] = path
        return env
    }

    public static func find(_ binary: String) throws -> String {
        for dir in path.split(separator: ":") {
            let p = "\(dir)/\(binary)"
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        throw FluidActError("\(binary) is not installed or not on PATH")
    }
}

/// How much YOLO mode lets run without asking.
public enum YoloLevel: String, Codable, CaseIterable, Sendable {
    /// Routine actions: ordinary pages, pasting, common shortcuts, everyday commands, drafts.
    case routine
    /// Everything except deleting, sending, posting, paying, passwords and accounts, Return, and full-access commands.
    case everything
}
