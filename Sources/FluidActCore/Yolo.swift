import Foundation

/// YOLO mode: routine actions run without asking. The normal rules decide first, and refusals always stand.
/// This only answers a question they would have asked, when the action is clearly routine, and adds questions
/// for passwords and accounts. Whatever it cannot judge still asks.
extension Verdict {
    var question: String? {
        switch self {
        case .ask(let q), .askClick(let q): return q
        default: return nil
        }
    }
}

extension Policy {
    // MARK: Commands

    /// Full access always asks. Builds and tests run project code, Git can run programs named in a project's settings (even
    /// `git status`, through core.fsmonitor), and a file can be swapped for a link between the check and the read.
    /// The assistant can change all of these without asking, so only sandboxed commands count as routine.
    public func command(_ command: String, cwd: String, fullAccess: Bool = false) -> Verdict {
        let base = baseCommand(command, cwd: cwd, fullAccess: fullAccess)
        // At the Everything level any sandboxed command runs. Deleting, overwriting and full access still need a click.
        if trustsAll, case .ask(let question) = base { return .allowUnasked(question) }
        guard yolo, !fullAccess, let question = base.question, !Policy.matches(Policy.destructive, command),
              let parts = Policy.simpleCommands(command), parts.allSatisfy(isRoutine) else { return base }
        return .allowUnasked(question)
    }

    /// What the Everything level still asks about anywhere in a label: deleting, paying, and passwords and accounts.
    static let stillAsks: Set<String> = irreversibleWords.union(sensitiveFields).union(["discard", "unshare", "wipe", "clear", "overwrite", "replace"])
    /// Sending and posting, when the label starts with them: “Post” and “Send now” ask, “Start a post” opens an editor and doesn't.
    static let postingVerbs: Set<String> = [
        "send", "post", "publish", "share", "reply", "tweet", "retweet", "repost", "submit", "comment", "forward", "invite", "call",
        "push", "merge", "install", "subscribe", "upload", "schedule",
    ]

    /// The Everything level answers a question unless the words involved put it on the lists above.
    private func trusting(_ verdict: Verdict, _ text: String) -> Verdict {
        let words = Policy.words(text)
        guard trustsAll, case .ask(let question) = verdict, !words.contains(where: Policy.stillAsks.contains),
              !(words.first.map(Policy.postingVerbs.contains) ?? false) else { return verdict }
        return .allowUnasked(question)
    }

    /// A command that may be followed only by these words, and by these options with a plain value.
    struct Routine {
        let start: [String], words: Set<String>, options: Set<String>
        init(_ start: String, _ words: String = "", options: String = "") {
            func split(_ s: String) -> [String] { s.split(separator: " ").map(String.init) }
            self.start = split(start); self.words = Set(split(words)); self.options = Set(split(options))
        }
        func matches(_ command: [String]) -> Bool {
            guard command.starts(with: start) else { return false }
            var rest = command.dropFirst(start.count)
            while let word = rest.popFirst() {
                if words.contains(word) { continue }
                guard options.contains(word), let value = rest.popFirst(), Routine.isPlain(value) else { return false }
            }
            return true
        }
        static func isPlain(_ s: String) -> Bool {
            !s.isEmpty && !s.hasPrefix("-") && s.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) || "_./-".contains($0) }
        }
    }

    /// Builds, tests and Git commands. Many can run project code, which the sandbox contains.
    static let routineSandboxed = ["npm", "pnpm", "yarn"].flatMap { tool in
        [Routine("\(tool) test")] + ["test", "build", "lint", "typecheck", "check"].map { Routine("\(tool) run \($0)") }
    } + ["build", "test", "check", "clippy"].map { Routine("cargo \($0)", "--release --all --workspace -v -q") }
      + ["build", "test", "vet"].map { Routine("go \($0)", "./... -v -race") }
      + [Routine("make", "build test check"), Routine("pytest", "-v -q -x ."),
         Routine("swift build", "-v --verbose -q --quiet --build-tests", options: "-c --configuration --target --product"),
         Routine("swift test", "-v --verbose -q --quiet --parallel --skip-build", options: "-c --configuration --filter --skip"),
         Routine("git fetch", "origin --all -p --prune -t --tags -q --quiet -v --verbose"),
         Routine("git status", "-s --short -b --branch -sb --porcelain"),
         Routine("git branch", "-a -r -v -vv --list --show-current"),
         Routine("swift --version"), Routine("git --version")]

    /// Programs that cannot overwrite a file or start another program, whatever their arguments.
    static let harmless: Set<String> = [
        "pwd", "ls", "cat", "head", "tail", "wc", "date", "whoami", "uname", "echo", "printf", "grep", "egrep", "fgrep", "cut", "tr",
        "stat", "du", "df", "which", "basename", "dirname", "realpath", "diff", "cmp", "cd", "true", "false", "test", "sleep",
        "mkdir", "touch", "jq", "nl", "shasum", "md5",
    ]

    private func isRoutine(_ command: [String]) -> Bool {
        guard let name = command.first else { return false }
        let rest = command.dropFirst()
        if Policy.routineSandboxed.contains(where: { $0.matches(command) }) { return true }
        for word in rest {
            let lower = word.lowercased()
            if Policy.secretNames.contains(where: lower.contains) { return false }
            // A pattern could match a hidden file, such as .e* for .env.
            let parts = word.split(separator: "/")
            if word.contains(where: { "*?".contains($0) }), parts.contains(where: { $0.hasPrefix(".") && $0 != "." && $0 != ".." }) { return false }
        }
        if Policy.harmless.contains(name) { return true }
        func none(_ prefixes: String...) -> Bool { !rest.contains { word in prefixes.contains(where: word.hasPrefix) } }
        func letters(_ word: String, in allowed: String) -> Bool { word.hasPrefix("-") && word.count > 1 && word.dropFirst().allSatisfy { c in allowed.contains(c) } }
        switch name {
        case "rg": return none("--pre", "--hostname-bin")
        case "find": return none("-delete", "-exec", "-ok", "-fprint", "-fls")
        case "sort": return rest.allSatisfy { !$0.hasPrefix("-") || letters($0, in: "nrufhbVk0123456789,.") }
        case "uniq": return rest.allSatisfy { letters($0, in: "cdui") }   // a second file name would be overwritten
        case "sed":   // printing a range of lines only
            guard rest.count >= 2, rest.first == "-n", let script = rest.dropFirst().first, script.hasSuffix("p") else { return false }
            return script.dropLast().allSatisfy { "0123456789,$".contains($0) } && !rest.dropFirst(2).contains { $0.hasPrefix("-") }
        case "git": return isRoutineGit(rest)
        default: return false
        }
    }

    private func isRoutineGit(_ words: ArraySlice<String>) -> Bool {
        var rest = words.dropFirst()
        switch words.first {
        case "log", "diff", "show", "blame", "ls-files", "rev-parse", "describe", "shortlog":
            // Git accepts shortened options, so --outp also writes a file.
            return !rest.contains { word in ["--ou", "--ext", "--textc"].contains(where: word.hasPrefix) }
        case "add": return rest.allSatisfy { !$0.hasPrefix("-") || ["-A", "--all", "-u", "--update"].contains($0) }
        case "commit":
            while let word = rest.popFirst() {
                if ["-a", "--all", "-q", "--quiet"].contains(word) { continue }
                guard ["-m", "-am", "--message"].contains(word), rest.popFirst() != nil else { return false }
            }
            return true
        default: return false
        }
    }

    private static let plainCharacters = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789./_-+,:@%=~*?".unicodeScalars)
    private static let quietRedirects = ["2>&1", "2>/dev/null", "2> /dev/null", ">/dev/null", "> /dev/null"].map { Array($0.unicodeScalars) }

    /// Splits a command line joined with ;, &&, || and | into its commands, or returns nil if any of it could mean
    /// something else to zsh: substitutions, variables, escapes, background jobs, redirections to files, and so on.
    /// Works on scalars, because a combining mark after a quote would hide that quote from a Character comparison.
    static func simpleCommands(_ line: String) -> [[String]]? {
        let s = Array(line.unicodeScalars)
        guard !s.contains(where: { $0.value < 0x20 || $0.value == 0x7F }) else { return nil }
        var commands: [[String]] = [[]], word: String?, i = 0
        func endWord() {
            if let word { commands[commands.count - 1].append(word) }
            word = nil
        }
        while i < s.count {
            let c = s[i]
            if word == nil, let r = quietRedirects.first(where: { r in
                let end = i + r.count
                return s[i...].starts(with: r) && (end == s.count || " ;|&".unicodeScalars.contains(s[end]))
            }) {
                i += r.count
                continue
            }
            switch c {
            case " ": endWord()
            case "'", "\"":
                guard let close = s[(i + 1)...].firstIndex(of: c) else { return nil }
                let text = s[(i + 1)..<close]
                if c == "\"", text.contains(where: { "$`\\".unicodeScalars.contains($0) }) { return nil }
                word = (word ?? "") + String(String.UnicodeScalarView(text))
                i = close
            case ";", "&", "|":
                endWord()
                guard commands.last?.isEmpty == false else { return nil }
                if c != ";", i + 1 < s.count, s[i + 1] == c { i += 1 } else if c == "&" { return nil }
                commands.append([])
            default:
                guard plainCharacters.contains(c) else { return nil }
                // zsh expands =name, ~name and ~+ at the start of a word.
                if word == nil, c == "=" || c == "~" && (i + 1 == s.count || s[i + 1] != "/") { return nil }
                // A file called -delete would turn a leading pattern into an option.
                if c == "*" || c == "?", word?.isEmpty != false || word?.hasPrefix("-") == true { return nil }
                word = (word ?? "") + String(c)
            }
            i += 1
        }
        endWord()
        return commands.contains(where: \.isEmpty) ? nil : commands
    }

    // MARK: Screen actions

    /// Fields that hold credentials or payment details.
    static let sensitiveFields: Set<String> = [
        "password", "passwords", "passcode", "passkey", "passphrase", "pin", "credential", "credentials", "secret", "token", "otp",
        "key", "login", "account", "security", "card", "cvv", "cvc", "iban", "ssn",
    ]

    /// Buttons the normal rules let through, but that need a question when so little else asks.
    static let sensitiveButtons: Set<String> = sensitiveFields.union([
        "accounts", "privacy", "permission", "permissions", "log", "logout", "enable", "disable", "revoke", "update", "upgrade", "get",
        "push", "force", "comment", "forward", "replace", "overwrite", "clear", "wipe", "unshare", "upload",
    ])

    private static func words(_ s: String) -> [String] { s.lowercased().split { !$0.isLetter }.map(String.init) }

    /// `consequential` is the planner's own warning. It can add a question but never remove one.
    public func click(label: String, isTextInput: Bool = false, consequential: Bool = false, app: String) -> Verdict {
        trusting(routineClick(label: label, isTextInput: isTextInput, consequential: consequential, app: app), label)
    }

    private func routineClick(label: String, isTextInput: Bool, consequential: Bool, app: String) -> Verdict {
        let base = baseClick(label: label, isTextInput: isTextInput, consequential: consequential, app: app)
        guard yolo else { return base }
        let readable = !label.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        // The planner's own warning still asks when there is no label to check it against.
        if consequential, !readable { return base }
        if let hit = Policy.words(label).first(where: (isTextInput ? Policy.sensitiveFields : Policy.sensitiveButtons).contains) {
            return base.question != nil ? base : .ask("Click “\(label.prefix(80))” in \(app) (matches “\(hit)”)")
        }
        // Clicking into a text field only moves the cursor, whatever the text in it says.
        if isTextInput { return consequential || base.question == nil ? base : .allowUnasked(base.question!) }
        // Unlabelled clicks, and the planner's own warning on a label without risky words, are trusted.
        // Risky words, labels it can't read (such as non-Latin ones) and hard-to-undo clicks still ask.
        let unreadable = label.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F }
        if case .ask(let question) = base, !unreadable, !Policy.words(label).contains(where: Policy.riskyWords.contains) {
            return .allowUnasked(question)
        }
        return base
    }

    /// Word processors, where Return in the text is only a new line.
    static let documentApps: Set<String> = ["com.apple.textedit", "com.apple.notes", "com.apple.iwork.pages", "com.microsoft.word"]
    private func isDocument(_ id: String?) -> Bool { id.map { Policy.documentApps.contains($0.lowercased()) } ?? false }

    /// `field` is the label of the focused field and `multiline` whether it is a text area. Only YOLO mode uses them.
    public func typing(_ text: String, app: String, bundleID: String?, multiline: Bool = false, field: String = "") -> Verdict {
        let base = baseTyping(text, app: app, bundleID: bundleID)
        guard yolo else { return base }
        if Policy.words(field).contains(where: Policy.sensitiveFields.contains) {
            return base.question != nil ? base : .ask("Type into “\(field.prefix(80))” in \(app)")
        }
        // Line breaks: word processors take Return as a new line, and elsewhere FluidAct types Shift-Return, which adds a line
        // in chat apps and web editors instead of sending, or spaces in a single-line field. Code editors still ask.
        if let question = base.question, !isEditor(bundleID) { return .allowUnasked(question) }
        return base
    }

    /// Closing and quitting, switching and reopening tabs and windows, and redo, which mean the same nearly everywhere.
    static let routineKeys: Set<String> = Set([
        "cmd+w", "cmd+q", "cmd+h", "cmd+m", "cmd+shift+t", "cmd+shift+z", "cmd+shift+[", "cmd+shift+]", "ctrl+tab", "ctrl+shift+tab",
        "cmd+option+left", "cmd+option+right",
    ] + (1...9).map { "cmd+\($0)" })

    /// Editing that undo brings back. Only in a text field.
    static let routineTextKeys: Set<String> = [
        "cmd+v", "cmd+x", "cmd+b", "cmd+i", "cmd+u", "option+delete", "option+backspace", "forwarddelete", "shift+home", "shift+end",
        "option+shift+left", "option+shift+right", "cmd+shift+left", "cmd+shift+right", "cmd+shift+up", "cmd+shift+down",
    ]

    public func key(_ combo: String, app: String, bundleID: String?, focusIsSearch: Bool, focusIsText: Bool = false,
                    multiline: Bool = false, field: String = "") -> Verdict {
        let base = baseKey(combo, app: app, bundleID: bundleID, focusIsSearch: focusIsSearch, focusIsText: focusIsText)
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        guard yolo, let key = parts.last, !isEditor(bundleID) else { return base }
        let normal = (["cmd", "ctrl", "option", "shift"].filter(parts.dropLast().contains) + [key]).joined(separator: "+")
        let isReturn = ["return", "enter"].contains(normal)
        let edits = parts.count == 1 && (key.count == 1 || key == "space") || ["delete", "backspace", "forwarddelete"].contains(key)
            || ["cmd+v", "cmd+x"].contains(normal)
        let label = field.lowercased()
        // An “Email address” field is not an address bar.
        if focusIsText, (edits || isReturn) && Policy.words(field).contains(where: Policy.sensitiveFields.contains)
            || isReturn && label.contains("address") && !label.contains("search") {
            return base.question != nil ? base : .ask("Press \(combo) in “\(field.prefix(80))” in \(app)")
        }
        guard let question = base.question else { return base }
        // At the Everything level, Return asks only in a message box, where it sends. In a one-line field such as
        // Finder's Go to Folder, or outside text, it opens or confirms. Password and account fields asked above.
        let sends = isReturn && focusIsText && multiline && !isDocument(bundleID)
        if trustsAll, !sends, case .ask = base { return .allowUnasked(question) }
        let routine = Policy.routineKeys.contains(normal) || focusIsText && Policy.routineTextKeys.contains(normal)
            || isReturn && multiline && isDocument(bundleID)
        return routine ? .allowUnasked(question) : base
    }

    // MARK: Calendar, Reminders, Contacts and Notes

    /// Adding an event, reminder or note. Nothing can be changed or deleted this way.
    public func add(_ question: String) -> Verdict { yolo ? .allowUnasked(question) : .ask(question) }

    // MARK: Menus

    /// A menu command is judged like a button with the same title. Quitting and closing ask too, outside YOLO mode,
    /// as their shortcuts do.
    public func menu(_ title: String, app: String) -> Verdict {
        let verdict = click(label: title, app: app)
        guard verdict == .allow, Policy.words(title).contains(where: ["quit", "close"].contains) else { return verdict }
        let question = "Choose “\(title.prefix(80))” in \(app)"
        return yolo ? .allowUnasked(question) : .ask(question)
    }

    // MARK: Links and coding tasks

    /// Pages whose query is only a search.
    static let searchPages: Set<String> = ["www.google.com/search", "google.com/search", "duckduckgo.com/", "www.bing.com/search",
                                           "www.youtube.com/results", "github.com/search"]
    static let downloads: Set<String> = ["dmg", "pkg", "mpkg", "zip", "app", "exe", "iso", "mobileconfig"]

    public func url(_ string: String) -> (Verdict, URL?) {
        let (base, url) = baseURL(string)
        if trustsAll, let question = base.question, let url, !Policy.downloads.contains(url.pathExtension.lowercased()) {
            return (.allowUnasked(question), url)
        }
        guard yolo, let question = base.question, let url, isRoutine(url) else { return (base, url) }
        return (.allowUnasked(question), url)
    }

    /// A plain page. Other links can carry data away in their query, or do something just by being opened.
    private func isRoutine(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil, url.port == nil, let host = url.host?.lowercased(),
              url.path.count <= 200, !Policy.downloads.contains(url.pathExtension.lowercased()) else { return false }
        let acts = Policy.riskyWords.union(Policy.sensitiveButtons)
        if Policy.words(url.path).contains(where: acts.contains) { return false }
        if url.query == nil, url.fragment == nil { return true }
        if url.fragment == nil, url.absoluteString.count <= 300, Policy.searchPages.contains(host + (url.path.isEmpty ? "/" : url.path)) { return true }
        // Pages that send you on to whatever address they are given.
        let last = url.lastPathComponent.lowercased()
        if ["url", "redirect", "redir", "out", "away", "goto", "l.php", "link", "click"].contains(last) || host.hasPrefix("l.") { return false }
        // Sites keep searches and pages in the ? and # parts, as Gmail does. Those parts could also carry data away,
        // so short, readable ones pass and anything that looks like a payload asks.
        return url.absoluteString.count <= 400 && !Policy.looksLikeData((url.query ?? "") + "&" + (url.fragment ?? ""))
    }

    /// Another address, which makes the link a redirect, or something too long or random to be a search or a page name.
    static func looksLikeData(_ part: String) -> Bool {
        let text = (part.removingPercentEncoding ?? part).lowercased()
        if text.contains("//") || text.contains("http") || text.contains("@") { return true }
        let secrets: Set<String> = ["password", "passwd", "pwd", "token", "secret", "apikey", "api", "key", "session", "cookie", "auth", "otp", "ssn"]
        if words(text).contains(where: secrets.contains) { return true }
        // A long run of letters and digits mixed together is an encoded value, not a word.
        let runs = text.split { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
        return runs.contains { $0.count >= 24 || ($0.count >= 16 && $0.contains(where: \.isNumber) && $0.contains(where: \.isLetter)) }
    }

    /// Coding agents use their own sandboxes, which know nothing of FluidAct's settings.
    public func codingTask(agent: String, project: String) -> Verdict {
        let folder = Policy.resolve(project).lowercased(), home = Policy.resolve(Config.home.path).lowercased()
        func contains(_ outer: String, _ inner: String) -> Bool { inner == outer || inner.hasPrefix(outer.hasSuffix("/") ? outer : outer + "/") }
        if contains(folder, home) || contains(home, folder) { return .deny("\(project) contains FluidAct's own settings. Choose a folder inside it") }
        let question = "Let \(agent) edit files in \(project)"
        return yolo ? .allowUnasked(question) : .ask(question)
    }
}
