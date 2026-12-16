import Foundation

public enum Verdict: Equatable {
    case allow
    /// The normal rules would ask this, but YOLO mode lets it run. Kept apart from `allow` so it can be logged.
    case allowUnasked(String)
    case ask(String)
    /// Ask, and accept only a click on the panel, not a spoken answer.
    case askClick(String)
    case deny(String)
}

/// Fixed rules that decide what may run. No model output can change these.
public struct Policy {
    let roots: [String]
    let blocked: Set<String>
    /// Routine actions run without asking; see Yolo.swift. Not read from the config here: the app sets it once the user has confirmed.
    var yolo = false
    /// YOLO mode's higher level: everything runs without asking except deleting, sending and posting. Only counts while `yolo` is on.
    var yoloFull = false
    var trustsAll: Bool { yolo && yoloFull }

    static let alwaysBlocked: Set<String> = [
        // FluidAct itself: it must not be able to click its own Allow button.
        "ai.fluidgrids.fluidact",
        // Secrets and system security.
        "com.apple.keychainaccess", "com.apple.passwords", "com.apple.systempreferences",
        "com.1password.1password", "com.agilebits.onepassword7", "com.bitwarden.desktop",
        "com.apple.securityagent", "com.apple.localauthentication.uiagent",
        // Anything that runs commands would bypass run_command's checks.
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty",
        "dev.warp.warp-stable", "net.kovidgoyal.kitty", "org.alacritty", "com.github.wez.wezterm",
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts",
    ]

    /// Editors with a built-in terminal: typing there needs approval.
    static let editors = ["com.microsoft.vscode", "com.todesktop.", "com.apple.dt.xcode",
                          "com.jetbrains.", "dev.zed.", "com.exafunction.windsurf"]

    public init(config: Config) {
        roots = config.projectRoots.map(Policy.resolve)
        yoloFull = config.yoloLevel == .everything
        blocked = Policy.alwaysBlocked.union(config.blockedApps.map { $0.lowercased() })
    }

    public static func resolve(_ path: String) -> String {
        URL(fileURLWithPath: (path as NSString).expandingTildeInPath)
            .standardizedFileURL.resolvingSymlinksInPath().path
    }

    public func isBlocked(app bundleID: String?) -> Bool {
        guard let id = bundleID?.lowercased() else { return false }
        return blocked.contains(id)
    }

    public var hasProjectFolders: Bool { !roots.isEmpty }

    public var defaultDirectory: String { roots.first ?? NSHomeDirectory() }

    public func isInsideRoots(_ path: String) -> Bool {
        let p = Policy.resolve(path)
        return roots.contains { p == $0 || p.hasPrefix($0 + "/") }
    }

    // MARK: Commands

    static let readOnly: Set<String> = ["pwd", "ls", "cat", "head", "tail", "wc", "date", "whoami", "uname"]
    static let secretNames = [".env", "id_rsa", "id_ed25519", ".pem", ".key", ".p8", ".p12", "credential",
                              "secret", ".netrc", ".npmrc", "token"]

    /// Refused even if the user would say yes. This is a backstop against obvious damage, not a complete list;
    /// the sandbox is what actually contains a command.
    static let forbidden = try! NSRegularExpression(pattern: #"""
        (?ix) (^|[\s;&|(`'"/]) ( sudo | doas | mkfs\S* | csrutil | spctl | tccutil | crontab | launchctl | nvram | dscl | visudo ) (\s|$)
        | \bdiskutil\s+(erase|partition|secureErase|apfs\s+delete) | \bdd\b.*\bof=/dev/
        | \brm\s+(-\S+\s+)+(--\s+)?["']?(/|~|\$\{?HOME\}?)/?\*?["']?(\s|;|&|\||$)
        | \b(curl|wget)\b.*\|\s*(\S*/)?(env\s+)?(ba|z|da|k)?sh\b | \b(curl|wget)\b.*\|\s*(\S*/)?(python|perl|ruby|node|osascript)
        | \bsecurity\s+(dump|find|export|unlock|delete) | :\(\)\s*\{
        """#)
    static let destructive = try! NSRegularExpression(pattern: #"""
        (?ix) (^|[\s;&|(`'"/]) ( rm | rmdir | unlink | shred | truncate | srm ) (\s|$) | -delete\b | -exec(dir)?\b
        | \bgit\b.*\b(reset\s+--hard|clean|push|checkout\s+(--|\.)|restore|stash\s+(drop|clear)|branch\s+-D|filter-branch|reflog) | \bdrop\s+(table|database)\b
        """#)
    static func matches(_ r: NSRegularExpression, _ s: String) -> Bool {
        r.firstMatch(in: s, range: NSRange(s.startIndex..., in: s)) != nil
    }

    /// Only plain read-only commands on files inside the project folders run without asking.
    func baseCommand(_ command: String, cwd: String, fullAccess: Bool) -> Verdict {
        if Policy.matches(Policy.forbidden, command) { return .deny("this command could damage the system or your accounts. The user can run it themselves in Terminal") }
        guard isInsideRoots(cwd) else { return .deny(roots.isEmpty ? "no project folder has been chosen yet. The user can add one in Settings > Projects" : "\(cwd) is outside the allowed project folders") }
        if fullAccess { return .askClick("Run a command with FULL ACCESS to your files and the internet") }
        if Policy.matches(Policy.destructive, command) { return .askClick("Run a command that may delete or overwrite work") }
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " ./_-+,:@%~"))
        guard command.unicodeScalars.allSatisfy(safe.contains) else { return .ask("Run a shell command") }
        let words = command.split(separator: " ").map(String.init)
        guard let name = words.first, Policy.readOnly.contains(name) else { return .ask("Run a shell command") }
        for word in words.dropFirst() {
            if word.hasPrefix("-") {
                if word.contains("/") || word.contains("~") { return .ask("Run a shell command") }
                continue
            }
            let path = word.hasPrefix("/") || word.hasPrefix("~") ? word : cwd + "/" + word
            if !isInsideRoots(path) { return .ask("Read files outside the project folders") }
            let lower = Policy.resolve(path).lowercased()
            if Policy.secretNames.contains(where: lower.contains) { return .ask("Read a file that may contain secrets") }
        }
        return .allow
    }

    // MARK: Screen actions

    static let riskyWords: Set<String> = [
        "send", "delete", "remove", "trash", "erase", "buy", "pay", "purchase", "checkout", "order", "submit",
        "post", "publish", "share", "reply", "tweet", "confirm", "install", "uninstall", "transfer", "subscribe",
        "unsubscribe", "merge", "deploy", "sign", "accept", "agree", "allow", "authorize", "approve", "grant",
        "discard", "reset", "empty", "archive", "book", "donate", "withdraw", "invite", "call",
    ]

    /// Hard to undo: these need a click on Allow, never a spoken yes.
    static let irreversibleWords: Set<String> = [
        "delete", "remove", "trash", "erase", "empty", "reset", "buy", "pay", "purchase", "checkout", "order", "transfer", "withdraw",
        "donate", "uninstall", "allow", "authorize", "grant", "deploy",
    ]

    func baseClick(label: String, isTextInput: Bool, consequential: Bool, app: String) -> Verdict {
        let words = label.lowercased().split { !$0.isLetter }.map(String.init)
        if let hit = words.first(where: Policy.irreversibleWords.contains) {
            return .askClick("Click “\(label.prefix(80))” in \(app) (matches “\(hit)”)")
        }
        if let hit = words.first(where: Policy.riskyWords.contains) {
            return .ask("Click “\(label.prefix(80))” in \(app) (matches “\(hit)”)")
        }
        if consequential { return .ask("Click “\(label.prefix(80))” in \(app), which may have lasting effects") }
        // The word list is English, so anything it cannot judge is the user's call.
        if label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return isTextInput ? .allow : .ask("Click something without a label in \(app)")
        }
        if !isTextInput, label.unicodeScalars.contains(where: { $0.properties.isAlphabetic && $0.value > 0x24F }) {
            return .ask("Click “\(label.prefix(80))” in \(app), whose label FluidAct can't check")
        }
        return .allow
    }

    func baseTyping(_ text: String, app: String, bundleID: String?) -> Verdict {
        if isEditor(bundleID) { return .ask("Type into \(app), which can run commands") }
        if text.contains(where: \.isNewline) { return .ask("Type text with line breaks into \(app); this may send it") }
        return .allow
    }

    /// Moving around, selecting, copying, undoing, finding and opening tabs. Every other shortcut asks,
    /// because apps give them their own meaning: cmd+shift+d sends in Mail.
    static let safeKeys: Set<String> = [
        "up", "down", "left", "right", "tab", "shift+tab", "escape", "esc", "home", "end", "pageup", "pagedown", "delete", "backspace",
        "shift+up", "shift+down", "shift+left", "shift+right", "cmd+up", "cmd+down", "cmd+left", "cmd+right",
        "option+left", "option+right", "cmd+a", "cmd+c", "cmd+z", "cmd+f", "cmd+g", "cmd+l", "cmd+t", "cmd+n", "cmd+r",
        "cmd+[", "cmd+]", "cmd+=", "cmd+-", "cmd+0", "cmd+,", "cmd+s",
    ]

    func baseKey(_ combo: String, app: String, bundleID: String?, focusIsSearch: Bool, focusIsText: Bool) -> Verdict {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        guard let key = parts.last else { return .deny("No key given") }
        if isEditor(bundleID) { return .ask("Press \(combo) in \(app), which can run commands") }
        let normal = (["cmd", "ctrl", "option", "shift"].filter(parts.dropLast().contains) + [key]).joined(separator: "+")
        if ["return", "enter"].contains(normal), focusIsSearch { return .allow }
        if ["return", "enter"].contains(key) { return .ask("Press \(combo) in \(app); this may submit or send") }
        if normal == "cmd+v" { return .ask("Paste into \(app). FluidAct doesn't know what is on the clipboard") }
        let erasing = ["delete", "backspace", "forwarddelete"].contains(key)
        if erasing, !focusIsText || parts.count > 1 { return .askClick("Press \(combo) in \(app); this may delete something") }
        // Single characters type text only in a text field; elsewhere they can be shortcuts, such as e to archive in Gmail.
        if parts.count == 1, focusIsText, key.count == 1 || key == "space" { return .allow }
        return Policy.safeKeys.contains(normal) ? .allow : .ask("Press \(combo) in \(app)")
    }

    func baseURL(_ string: String) -> (Verdict, URL?) {
        guard let url = URL(string: string), let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty else { return (.deny("Only http and https links can be opened"), nil) }
        return (.ask("Open \(string)"), url)
    }

    func isEditor(_ id: String?) -> Bool {
        guard let id = id?.lowercased() else { return false }
        return Policy.editors.contains(where: id.hasPrefix)
    }
}

public struct ApprovalRequest {
    public let title: String
    public let detail: String
    /// Only exact commands and single sites can be remembered.
    public let allowsSession: Bool
    /// A spoken answer is not accepted.
    public let clickOnly: Bool

    public init(title: String, detail: String, allowsSession: Bool, clickOnly: Bool) {
        self.title = title; self.detail = detail; self.allowsSession = allowsSession; self.clickOnly = clickOnly
    }
}

public enum Decision { case deny, once, session }

public protocol Approver: AnyObject {
    func approve(_ request: ApprovalRequest) async -> Decision
    func cancelPending()
}
