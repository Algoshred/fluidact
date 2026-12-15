import AppKit

public typealias JSON = [String: Any]

public struct ToolResult {
    var content: [JSON]
    var isError = false
    static func text(_ s: String, error: Bool = false) -> ToolResult {
        ToolResult(content: [["type": "text", "text": s]], isError: error)
    }
    public var plainText: String { content.compactMap { $0["text"] as? String }.joined(separator: "\n") }
}

/// Everything the model can do. Each call passes through Policy, and through the user when Policy says ask.
public final class Tools {
    private var settings: Config
    private var config: Config { lock.withLock { settings } }
    private var rules: Policy
    private var policy: Policy { lock.withLock { rules } }
    private let mac = Mac()
    private let approver: Approver
    private let lock = NSLock()
    private var epoch = 0
    private var approved = Set<String>()
    private var command: RunningProcess?
    private var jobs: [Int: CodingJob] = [:]
    private var preview = false
    /// When the running batch last had the user's agreement. Later user input means its plan is out of date.
    private var batchMark: Date?
    private var box: Sandbox
    private var sandbox: Sandbox { lock.withLock { box } }
    /// Whether Esc Esc would be noticed. Without it, no input is sent.
    public var stopKeyReady: (() -> Bool)?
    /// In preview, FluidAct reads the screen and says what it would do, but changes nothing.
    public var previewOnly: Bool {
        get { lock.withLock { preview } }
        set { lock.withLock { preview = newValue } }
    }
    /// Routine actions run without asking. Always starts off: only the app sets it, once the user has confirmed.
    public var yolo: Bool {
        get { policy.yolo }
        set {
            let changed = lock.withLock { () -> Bool in
                defer { rules.yolo = newValue }
                return rules.yolo != newValue
            }
            if changed { audit("yolo_mode", [:], outcome: newValue ? "on" : "off") }
        }
    }
    public var onActivity: ((String) -> Void)?
    /// Called before input is sent, so the panel can give up keyboard focus.
    /// FluidAct's own window covers this point, measured from the top left of the main screen.
    public var makeWay: ((CGPoint) async -> Void)?
    public var beforeInput: (() async -> Void)?

    public init(config: Config, approver: Approver) {
        settings = config
        self.approver = approver
        rules = Policy(config: config)
        box = Sandbox(config: config)
    }

    /// Applies new folders, blocked apps and agent. Permissions given for this session are forgotten, since they were for the old settings.
    public func update(_ new: Config) {
        let policy = Policy(config: new), sandbox = Sandbox(config: new)
        lock.withLock {
            let yolo = rules.yolo
            settings = new; rules = policy; box = sandbox
            rules.yolo = yolo
            approved = []
        }
    }

    public var currentEpoch: Int { lock.withLock { epoch } }

    /// Stops queued calls, approvals and commands, and coding tasks unless told to keep them.
    public func stopAll(includingTasks: Bool = true) {
        let running: [RunningProcess] = lock.withLock {
            epoch += 1
            return [command].compactMap { $0 } + (includingTasks ? Array(jobs.values) : []).filter { $0.process.exitCode == nil }.map(\.process)
        }
        running.forEach { $0.stop() }
        approver.cancelPending()
    }

    static let stepActions: Set<String> = ["click", "type_text", "press_key", "scroll", "wait"]
    static let maxSteps = 25

    /// Checks the whole list up front, so a malformed later step cannot leave the job half done.
    static func steps(_ a: JSON) throws -> [(name: String, args: JSON)] {
        guard let raw = a["steps"] as? [JSON], !raw.isEmpty, raw.count <= maxSteps else { throw FluidActError("Give 1 to \(maxSteps) steps") }
        return try raw.enumerated().map { i, step in
            guard let name = step["action"] as? String, stepActions.contains(name) else { throw FluidActError("Step \(i + 1) has an unknown action") }
            if name == "type_text", (step["text"] as? String ?? "").isEmpty { throw FluidActError("Step \(i + 1) needs text") }
            if name == "press_key" { _ = try Mac.parse(step["key"] as? String ?? "") }
            if name == "scroll", step["direction"] as? String == nil { throw FluidActError("Step \(i + 1) needs a direction") }
            return (name, step)
        }
    }

    public static let definitions: [JSON] = {
        func tool(_ name: String, _ description: String, _ props: [String: JSON] = [:], _ required: [String] = []) -> JSON {
            ["name": name, "description": description,
             "inputSchema": ["type": "object", "properties": props, "required": required, "additionalProperties": false] as JSON]
        }
        func p(_ type: String, _ d: String) -> JSON { ["type": type, "description": d] }
        let element = p("integer", "Element number from look")
        let consequential = p("boolean", "click: true if this could send, submit, delete, buy, share or change something lasting")
        let x = p("number", "x in the last screenshot"), y = p("number", "y in the last screenshot")
        return [
            tool("look", "Read the front app's window as a numbered list of elements. Fast; prefer it over screenshot."),
            tool("screenshot", "Capture the screen. Use when look does not show what you need."),
            tool("open_app", "Open an app or bring it to the front.", ["name": p("string", "App name")], ["name"]),
            tool("open_url", "Open a web link in the default browser.", ["url": p("string", "http or https URL")], ["url"]),
            tool("click", "Click an element, or a point in the last screenshot. Returns the updated window.",
                 ["element": element, "x": x, "y": y, "count": p("integer", "2 for a double click"),
                  "right": p("boolean", "Right click"), "consequential": consequential]),
            tool("type_text", "Type text. With element, clicks it first. Returns the updated window.",
                 ["text": p("string", "Text to type"), "element": element], ["text"]),
            tool("press_key", "Press a key or shortcut, such as return, escape or cmd+shift+t. Returns the updated window.",
                 ["key": p("string", "Keys joined with +; modifiers are cmd, shift, option, ctrl")], ["key"]),
            tool("scroll", "Scroll the front window. Returns the updated window.",
                 ["direction": ["type": "string", "enum": ["up", "down", "left", "right"]],
                  "amount": p("integer", "Lines, default 10"), "element": element], ["direction"]),
            tool("do_steps", "Do several actions in one call, in order. Much faster than separate calls: use it whenever you already know the next steps from the current window. Stops at the first failure. Returns the updated window.",
                 ["steps": ["type": "array", "minItems": 1, "maxItems": maxSteps, "items": [
                    "type": "object", "required": ["action"], "additionalProperties": false, "properties": [
                        "action": ["type": "string", "enum": stepActions.sorted()] as JSON, "element": element, "x": x, "y": y,
                        "count": p("integer", "click: 2 for a double click"), "right": p("boolean", "click: right click"), "consequential": consequential,
                        "text": p("string", "type_text"), "key": p("string", "press_key"),
                        "direction": ["type": "string", "enum": ["up", "down", "left", "right"]] as JSON,
                        "amount": p("integer", "scroll: lines"), "seconds": p("number", "wait")] as JSON] as JSON]], ["steps"]),
            tool("wait", "Wait for something to load, then read the window.", ["seconds": p("number", "Up to 10")], ["seconds"]),
            tool("run_command", "Run a zsh command in a project folder. It is sandboxed: it can write only to project folders, has no internet, and can never read browser profiles, mail, messages, keychains or other apps' private data, so use the screen for those. Do not use it for coding work.",
                 ["command": p("string", "Command"), "directory": p("string", "Working folder; defaults to the first project folder"),
                  "timeout": p("integer", "Seconds, default 60, at most 600"),
                  "full_access": p("boolean", "Run without the sandbox, for example to install packages or push. The user must click to allow it, so use it only when the sandbox would stop the job.")], ["command"]),
            tool("start_coding_task", "Start a terminal coding agent in a project. It runs in the background; returns a task id.",
                 ["project": p("string", "Existing project folder"), "prompt": p("string", "Complete, self-contained instructions"),
                  "agent": ["type": "string", "enum": ["claude", "codex"]]], ["project", "prompt"]),
            tool("coding_task_status", "Get a coding task's state and recent output. wait_seconds returns early if it finishes.",
                 ["id": p("integer", "Task id"), "wait_seconds": p("number", "Up to 60")], ["id"]),
            tool("stop_coding_task", "Stop a coding task.", ["id": p("integer", "Task id")], ["id"]),
        ]
    }()

    public func call(_ name: String, _ args: JSON, epoch e: Int) async -> ToolResult {
        guard e == currentEpoch else { return .text("Stopped by the user", error: true) }
        if previewOnly, !["look", "screenshot", "wait", "coding_task_status", "stop_coding_task"].contains(name) {
            onActivity?("Would do: " + Tools.describe(name, args))
            audit(name, args, outcome: "preview")
            return .text("Preview mode is on, so this was NOT done. Tell the user what you would do, without claiming it happened.")
        }
        onActivity?(Tools.describe(name, args))
        var result: ToolResult
        let started = Date()
        do { result = try await run(name, args, e) }
        catch { result = .text(error.localizedDescription, error: true) }
        audit(name, args, outcome: result.isError ? "failed" : "done", ms: Int(Date().timeIntervalSince(started) * 1000))
        return result
    }

    static func describe(_ name: String, _ a: JSON) -> String {
        switch name {
        case "look": return "Reading the window"
        case "screenshot": return "Taking a screenshot"
        case "open_app": return "Opening \(a["name"] ?? "app")"
        case "open_url": return "Opening \(a["url"] ?? "link")"
        case "click": return "Clicking"
        case "type_text": return "Typing"
        case "press_key": return "Pressing \(a["key"] ?? "key")"
        case "do_steps": return "Doing \((a["steps"] as? [Any])?.count ?? 0) steps"
        case "run_command": return "$ \(a["command"] ?? "")"
        case "start_coding_task": return "Starting coding task in \(a["project"] ?? "?")"
        default: return name.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func check(_ e: Int) throws {
        if e != currentEpoch { throw FluidActError("Stopped by the user") }
    }

    private func gate(_ verdict: Verdict, key: String? = nil, detail: String, _ e: Int) async throws {
        switch verdict {
        case .allow: return
        case .allowUnasked(let title): audit("approval", ["request": title], outcome: "not asked (YOLO mode)")
        case .deny(let why): throw FluidActError("Not allowed: \(why)")
        case .ask(let title), .askClick(let title):
            var clickOnly = false
            if case .askClick = verdict { clickOnly = true }
            if !clickOnly, let key, lock.withLock({ approved.contains(key) }) { return }
            let decision = await approver.approve(ApprovalRequest(title: title, detail: detail, allowsSession: key != nil && !clickOnly, clickOnly: clickOnly))
            audit("approval", ["request": title], outcome: "\(decision)")
            if batchMark != nil { batchMark = Date() }
            try check(e)
            if decision == .deny { throw FluidActError("The user declined this action. Do not try another way to do the same thing.") }
            if !clickOnly, let key, decision == .session { lock.withLock { _ = approved.insert(key) } }
        }
    }

    private func usableFrontApp() throws -> NSRunningApplication {
        let app = try mac.frontApp()
        if policy.isBlocked(app: app.bundleIdentifier) || app.processIdentifier == getpid() {
            throw FluidActError("\(app.localizedName ?? "This app") is blocked. FluidAct cannot read or control it.")
        }
        return app
    }

    private func settled(_ e: Int, _ done: String, delay: UInt64 = 300) async throws -> ToolResult {
        try await Task.sleep(nanoseconds: delay * 1_000_000)
        try check(e)
        // The action already happened, so failing to read the window is not a failed action.
        do { return .text("\(done)\n\n" + (try mac.snapshot(usableFrontApp()))) }
        catch { return .text("\(done)\n\nCould not read the window: \(error.localizedDescription)") }
    }

    private func ready(_ e: Int, expecting pid: pid_t? = nil) async throws {
        await beforeInput?()
        try await mac.waitForUser()
        try check(e)
        guard stopKeyReady?() == true else {
            throw FluidActError("Nothing was sent, because pressing Esc twice wouldn't stop FluidAct right now. This happens while a password field is active. Ask the user to do this part.")
        }
        if let batchMark, mac.userActed(since: batchMark) {
            throw FluidActError("The user started using the Mac, so the remaining steps were not run. Call look before continuing.")
        }
        if let pid, try usableFrontApp().processIdentifier != pid {
            throw FluidActError("A different app came to the front, so nothing was sent. Call look.")
        }
    }

    /// Finds a target, asking FluidAct's own window to step aside if it is on top.
    private func target(_ a: JSON) async throws -> Mac.Target {
        let element = (a["element"] as? NSNumber)?.intValue
        let x = (a["x"] as? NSNumber)?.doubleValue, y = (a["y"] as? NSNumber)?.doubleValue
        for _ in 0..<2 {
            do { return try mac.target(element: element, x: x, y: y) }
            catch let covered as Mac.Covered {
                await makeWay?(covered.point)
                try await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        return try mac.target(element: element, x: x, y: y)
    }

    private func clickTarget(_ a: JSON, _ e: Int) async throws {
        func locate() async throws -> Mac.Target {
            let t = try await target(a)
            let owner = NSRunningApplication(processIdentifier: t.pid)
            if t.pid == getpid() || policy.isBlocked(app: owner?.bundleIdentifier) {
                throw FluidActError("\(owner?.localizedName ?? "That app") is blocked")
            }
            return t
        }
        let first = try await locate()
        let app = NSRunningApplication(processIdentifier: first.pid)?.localizedName ?? "the app"
        try await gate(policy.click(label: first.label, isTextInput: first.isTextInput,
                                           consequential: a["consequential"] as? Bool ?? false, app: app), detail: first.label, e)
        try await ready(e)
        let now = try await locate()
        guard now.label == first.label, now.pid == first.pid else { throw FluidActError("The screen changed before the click. Call look again.") }
        mac.click(now.point, count: (a["count"] as? NSNumber)?.intValue ?? 1, right: a["right"] as? Bool ?? false)
    }

    /// Performs one screen action. Returns what was done and how long the app needs to react, in ms.
    private func act(_ name: String, _ a: JSON, _ e: Int) async throws -> (String, UInt64) {
        func string(_ k: String) throws -> String {
            guard let s = a[k] as? String, !s.isEmpty else { throw FluidActError("Missing \(k)") }
            return s
        }
        switch name {
        case "click":
            try await clickTarget(a, e)
            return ("Clicked", 300)

        case "type_text":
            let text = try string("text")
            try mac.requireControl()
            let app = try usableFrontApp()
            // With an element, clickTarget checks the field's label instead.
            let focus = policy.yolo && a["element"] == nil ? mac.focus(app) : Mac.Focus()
            try await gate(policy.typing(text, app: app.localizedName ?? "the app", bundleID: app.bundleIdentifier,
                                         multiline: focus.isMultiline, field: focus.label), detail: text, e)
            if a["element"] != nil {
                try await clickTarget(a, e)
                try await Task.sleep(nanoseconds: 120_000_000)
            }
            try await ready(e, expecting: app.processIdentifier)
            try mac.type(text) { [self] in
                currentEpoch == e && NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
            }
            return ("Typed \(text.count) characters", 300)

        case "press_key":
            let key = try string("key")
            _ = try Mac.parse(key)
            try mac.requireControl()
            let app = try usableFrontApp()
            let focus = mac.focus(app)
            try await gate(policy.key(key, app: app.localizedName ?? "the app", bundleID: app.bundleIdentifier,
                                      focusIsSearch: focus.isSearch, focusIsText: focus.isText,
                                      multiline: focus.isMultiline, field: focus.label), detail: key, e)
            try await ready(e, expecting: app.processIdentifier)
            try mac.press(key)
            return ("Pressed \(key)", 450)

        case "scroll":
            let amount = Int32(max(1, min((a["amount"] as? NSNumber)?.intValue ?? 10, 100)))
            try mac.requireControl()
            _ = try usableFrontApp()
            let at = a["element"] == nil ? nil : try await target(["element": a["element"]!]).point
            try await ready(e)
            switch try string("direction") {
            case "up": mac.scroll(at: at, dx: 0, dy: amount)
            case "down": mac.scroll(at: at, dx: 0, dy: -amount)
            case "left": mac.scroll(at: at, dx: amount, dy: 0)
            case "right": mac.scroll(at: at, dx: -amount, dy: 0)
            default: throw FluidActError("Unknown direction")
            }
            return ("Scrolled", 300)

        case "wait":
            let s = max(0, min((a["seconds"] as? NSNumber)?.doubleValue ?? 1, 10))
            return ("Waited", UInt64(s * 1000))

        default: throw FluidActError("Unknown action \(name)")
        }
    }

    private func run(_ name: String, _ a: JSON, _ e: Int) async throws -> ToolResult {
        func string(_ k: String) throws -> String {
            guard let s = a[k] as? String, !s.isEmpty else { throw FluidActError("Missing \(k)") }
            return s
        }
        switch name {
        case "look":
            return .text(try mac.snapshot(usableFrontApp()))

        case "screenshot":
            let (data, w, h) = try await mac.screenshot(excluding: policy.isBlocked(app:))
            return ToolResult(content: [["type": "text", "text": "Screenshot, \(w)x\(h)"],
                                        ["type": "image", "data": data.base64EncodedString(), "mimeType": "image/jpeg"]])

        case "open_app":
            let wanted = try string("name")
            guard let url = Mac.findApp(wanted) else { throw FluidActError("No app named \(wanted)") }
            if policy.isBlocked(app: Bundle(url: url)?.bundleIdentifier) { throw FluidActError("\(wanted) is blocked") }
            _ = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return try await settled(e, "Opened \(url.deletingPathExtension().lastPathComponent)", delay: 900)

        case "open_url":
            let (verdict, url) = policy.url(try string("url"))
            // "Allow for session" covers one site, not all links.
            try await gate(verdict, key: "url:\(url?.host ?? "")", detail: "Allowing for the session covers \(url?.host ?? "this site")", e)
            guard let url else { throw FluidActError("Bad link") }
            _ = try await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
            return try await settled(e, "Opened \(url.absoluteString)", delay: 1500)

        case "click", "type_text", "press_key", "scroll", "wait":
            let (done, delay) = try await act(name, a, e)
            return try await settled(e, done, delay: delay)

        case "do_steps":
            let steps = try Tools.steps(a)
            let app = try usableFrontApp()
            var done: [String] = []
            try await ready(e, expecting: app.processIdentifier)
            batchMark = Date()
            defer { batchMark = nil }
            for (i, step) in steps.enumerated() {
                do {
                    try check(e)
                    // Later steps were planned for this app; never carry them into another one.
                    guard try usableFrontApp().processIdentifier == app.processIdentifier else { throw FluidActError("A different app came to the front") }
                    let (text, delay) = try await act(step.name, step.args, e)
                    done.append("\(i + 1). \(text)")
                    if i < steps.count - 1 { try await Task.sleep(nanoseconds: (step.name == "wait" ? delay : min(delay, 120)) * 1_000_000) }
                } catch {
                    try check(e)
                    let why = "Step \(i + 1) of \(steps.count) (\(step.name)) failed: \(error.localizedDescription) Later steps were not run."
                    var r = try await settled(e, (done + [why]).joined(separator: "\n"))
                    r.isError = true
                    return r
                }
            }
            return try await settled(e, done.joined(separator: "\n"))

        case "run_command":
            let cmd = try string("command")
            let cwd = Policy.resolve(a["directory"] as? String ?? policy.defaultDirectory)
            try requireDirectory(cwd)
            let full = a["full_access"] as? Bool ?? false
            try await gate(policy.command(cmd, cwd: cwd, fullAccess: full), key: "cmd:\(cwd)\u{0}\(cmd)",
                           detail: "\(cmd)\n\nin \(cwd)" + (full ? "\n\nNOT sandboxed" : ""), e)
            let timeout = Double(max(1, min((a["timeout"] as? NSNumber)?.intValue ?? 60, 600)))
            let shell = ["/bin/zsh", "-f", "-c", cmd]
            let p = try launch(full ? shell : sandbox.wrap(shell), cwd: cwd, log: "command.log", e) { self.command = $0 }
            let finished = await p.wait(timeout)
            lock.withLock { command = nil }
            try check(e)
            if !finished {
                p.stop()
                return .text("Timed out after \(Int(timeout)) s\n\(p.output())", error: true)
            }
            let code = p.exitCode ?? -1
            return .text("Exit code \(code)\n\(p.output())", error: code != 0)

        case "start_coding_task":
            let project = Policy.resolve(try string("project")), prompt = try string("prompt")
            let agent = a["agent"] as? String ?? config.codingAgent
            guard policy.isInsideRoots(project) else { throw FluidActError(policy.hasProjectFolders ? "\(project) is outside the allowed project folders" : "No project folder has been chosen yet. The user can add one in Settings > Projects.") }
            try requireDirectory(project)
            let verdict = policy.codingTask(agent: agent, project: project)
            var unasked = false
            if case .allowUnasked = verdict { unasked = true }
            let argv = try CodingJob.arguments(agent: agent, project: project, prompt: prompt, unasked: unasked)
            try await gate(verdict, detail: prompt, e)
            let id = lock.withLock { (jobs.keys.max() ?? 0) + 1 }
            _ = try launch(argv, cwd: project, log: "task-\(getpid())-\(id).log", e) {
                self.jobs[id] = CodingJob(id: id, agent: agent, project: project, process: $0)
            }
            return .text("Started task \(id) with \(agent)")

        case "coding_task_status":
            let job = try self.job(a)
            let wait = max(0, min((a["wait_seconds"] as? NSNumber)?.doubleValue ?? 0, 60))
            _ = await job.process.wait(wait)
            try check(e)
            return .text(job.summary)

        case "stop_coding_task":
            let job = try self.job(a)
            if job.process.exitCode == nil { job.process.stop(); _ = await job.process.wait(3) }
            return .text(job.summary)

        default: throw FluidActError("Unknown tool \(name)")
        }
    }

    private func requireDirectory(_ path: String) throws {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue
        else { throw FluidActError("\(path) is not a folder") }
    }

    /// Starts and registers a process under the lock, so stopAll cannot miss one that is just starting.
    private func launch(_ argv: [String], cwd: String, log: String, _ e: Int, register: (RunningProcess) -> Void) throws -> RunningProcess {
        let dir = Config.home.appendingPathComponent("logs")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return try lock.withLock {
            guard e == epoch else { throw FluidActError("Stopped by the user") }
            let p = try RunningProcess(argv, cwd: cwd, log: dir.appendingPathComponent(log))
            register(p)
            return p
        }
    }

    private func job(_ a: JSON) throws -> CodingJob {
        guard let id = (a["id"] as? NSNumber)?.intValue, let job = lock.withLock({ jobs[id] }) else { throw FluidActError("No such coding task") }
        return job
    }

    /// Local action history. Typed text is not recorded, only its length.
    private func audit(_ name: String, _ args: JSON, outcome: String, ms: Int? = nil) {
        func redact(_ a: JSON) -> JSON {
            var a = a
            if let t = a["text"] as? String { a["text"] = "(\(t.count) characters)" }
            return a
        }
        var args = redact(args)
        if let steps = args["steps"] as? [JSON] { args["steps"] = steps.map(redact) }
        var entry: JSON = ["time": ISO8601DateFormatter().string(from: Date()), "tool": name, "args": args, "outcome": outcome]
        if let ms { entry["ms"] = ms }   // how long the action took; the gaps between entries are the AI deciding
        guard var line = try? JSONSerialization.data(withJSONObject: entry, options: [.sortedKeys, .withoutEscapingSlashes]) else { return }
        line.append(10)
        let file = Config.home.appendingPathComponent("audit.jsonl")
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        if let h = try? FileHandle(forWritingTo: file) { _ = try? h.seekToEnd(); try? h.write(contentsOf: line); try? h.close() }
    }
}
