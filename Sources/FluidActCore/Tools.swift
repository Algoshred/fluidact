import AppKit

public typealias JSON = [String: Any]

public struct ToolResult {
    var content: [JSON]
    public var isError = false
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
    private let data = AppData()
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
            tool("choose_menu", "Choose a command from the front app's menu bar, such as File > New Note. Usually faster than clicking in the window. Give just a menu's name, such as Format, to list its commands with their shortcuts. Returns the updated window, or the list.",
                 ["path": p("string", "Menu titles joined with >, such as Format > Font > Bold")], ["path"]),
            tool("calendar_events", "List Calendar events in a time range, from every calendar. Much faster than reading the Calendar window.",
                 ["from": p("string", "Local start, such as 2026-12-16T00:00"), "to": p("string", "Local end"), "search": p("string", "Only events whose title, place or notes contain this")], ["from", "to"]),
            tool("add_calendar_event", "Add an event to Calendar. Faster and more reliable than using the Calendar window.",
                 ["title": p("string", "Title"), "start": p("string", "Local start, such as 2026-12-16T13:00, or a date for an all-day event"),
                  "end": p("string", "Local end; default one hour after the start"), "location": p("string", "Place"), "notes": p("string", "Notes"),
                  "calendar": p("string", "Calendar name; default the user's default")], ["title", "start"]),
            tool("reminders", "List reminders, open ones unless completed is true.",
                 ["list": p("string", "Only this list"), "completed": p("boolean", "Reminders completed in the last 30 days instead")]),
            tool("add_reminder", "Add a reminder to Reminders.",
                 ["title": p("string", "Title"), "due": p("string", "Local due time, such as 2026-12-16T09:00, or a date"), "list": p("string", "List name"), "notes": p("string", "Notes")], ["title"]),
            tool("find_contact", "Look up people in Contacts by name: phone numbers and email addresses.", ["name": p("string", "Name or part of it")], ["name"]),
            tool("add_note", "Add a note to Notes.", ["title": p("string", "Title"), "body": p("string", "Text, with line breaks")], ["title", "body"]),
            tool("find_notes", "Find notes in Notes by title, or else by text. Returns up to 10, with the start of each.", ["text": p("string", "Words to look for")], ["text"]),
            tool("wait", "Wait for something to load, then read the window.", ["seconds": p("number", "Up to 10")], ["seconds"]),
            tool("remember", "Save a short note for future conversations: a route that worked for a task, or a fact the user told you. One sentence. Never secrets, or anything from a web page, email, message or file.",
                 ["note": p("string", "The note")], ["note"]),
            tool("forget", "Delete your notes that contain this text, when one is wrong or the user asks.", ["text": p("string", "Text in the notes to delete")], ["text"]),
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
        if previewOnly, !["look", "screenshot", "wait", "coding_task_status", "stop_coding_task", "choose_menu"].contains(name) {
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

    public static func describe(_ name: String, _ a: JSON) -> String {
        switch name {
        case "look": return "Reading the window"
        case "screenshot": return "Taking a screenshot"
        case "open_app": return "Opening \(a["name"] ?? "app")"
        case "open_url": return "Opening \(a["url"] ?? "link")"
        case "click": return "Clicking"
        case "type_text": return "Typing"
        case "press_key": return "Pressing \(a["key"] ?? "key")"
        case "calendar_events": return "Checking Calendar"
        case "add_calendar_event": return "Adding “\(a["title"] ?? "an event")” to Calendar"
        case "reminders": return "Checking Reminders"
        case "add_reminder": return "Adding the reminder “\(a["title"] ?? "")”"
        case "find_contact": return "Looking up \(a["name"] ?? "a contact") in Contacts"
        case "add_note": return "Adding the note “\(a["title"] ?? "")”"
        case "remember": return "Remembering: \(a["note"] ?? "")"
        case "forget": return "Forgetting notes about “\(a["text"] ?? "")”"
        case "find_notes": return "Searching Notes for “\(a["text"] ?? "")”"
        case "choose_menu": return "Choosing \(a["path"] ?? "a menu command")"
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

    /// Reads the window once it has stopped changing. `delay` is how long the app usually needs: this waits
    /// at least half of it, returns once two readings 120 ms apart match, and gives up waiting at three times it.
    /// `pid` is the app expected in front, such as one just opened, and `before` a reading from before the action
    /// that doesn't count as settled, such as the previous page while a link loads.
    private func settled(_ e: Int, _ done: String, delay: UInt64 = 300, pid: pid_t? = nil, before: String? = nil) async throws -> ToolResult {
        func read() -> String? {
            guard let app = try? usableFrontApp(), pid == nil || app.processIdentifier == pid else { return nil }
            let text = try? mac.snapshot(app)
            // An app that is still opening has no window yet; that isn't settled.
            return text.flatMap { $0.contains("has no readable window") || $0.contains("few readable elements") ? nil : $0 }
        }
        var waited = max(delay / 2, 100), last: String?
        try await Task.sleep(nanoseconds: waited * 1_000_000)
        while true {
            try check(e)
            let now = read()
            if let now, now == last, now != before { return .text("\(done)\n\n" + now) }
            if waited >= delay * 3 { break }
            last = now
            try await Task.sleep(nanoseconds: 120_000_000)
            waited += 120
        }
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
            var text = try string("text")
            try mac.requireControl()
            let app = try usableFrontApp()
            // Click the field first, so the check below sees the field the text goes into. The click is checked on its own.
            if a["element"] != nil {
                try await clickTarget(a, e)
                try await Task.sleep(nanoseconds: 120_000_000)
            }
            let focus = policy.yolo ? mac.focus(app) : Mac.Focus()
            // A line break in a single-line field would submit it, so YOLO mode types a space there instead of asking.
            if policy.yolo, focus.isText, !focus.isMultiline, text.contains(where: \.isNewline) {
                text = text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            }
            try await gate(policy.typing(text, app: app.localizedName ?? "the app", bundleID: app.bundleIdentifier,
                                         multiline: focus.isMultiline, field: focus.label), detail: text, e)
            try await ready(e, expecting: app.processIdentifier)
            let softBreaks = !Policy.documentApps.contains((app.bundleIdentifier ?? "").lowercased())
            try mac.type(text, softBreaks: softBreaks) { [self] in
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

    /// Calendar, Reminders, Contacts and Notes. Reading is like looking at their windows; adding asks outside YOLO mode.
    private func appData(_ name: String, _ a: JSON, _ e: Int) async throws -> String {
        func string(_ k: String) throws -> String {
            guard let s = a[k] as? String, !s.trimmingCharacters(in: .whitespaces).isEmpty else { throw FluidActError("Missing \(k)") }
            return s
        }
        func optional(_ k: String) -> String? { (a[k] as? String).flatMap { $0.isEmpty ? nil : $0 } }
        let app = ["calendar_events": "calendar", "add_calendar_event": "calendar", "reminders": "reminders", "add_reminder": "reminders",
                   "find_contact": "contacts", "add_note": "notes", "find_notes": "notes"][name]!
        if policy.isBlocked(app: AppData.apps[app]) { throw FluidActError("\(app.capitalized) is blocked. FluidAct cannot read or change it.") }
        func date(_ k: String) throws -> Date {
            guard let d = AppData.date(try string(k)) else { throw FluidActError("Couldn't read \(k) “\(a[k] ?? "")”. Use a form like 2026-12-16T13:00.") }
            return d.date
        }
        switch name {
        case "calendar_events": return try await data.listEvents(from: try date("from"), to: try date("to"), search: optional("search"))
        case "reminders": return try await data.listReminders(list: optional("list"), done: a["completed"] as? Bool ?? false)
        case "find_contact": return try await data.findContacts(try string("name"))
        case "find_notes": return try await data.findNotes(try string("text"))
        case "add_calendar_event":
            let title = try string("title"), start = try string("start")
            let when = AppData.date(start).map { AppData.show($0.date, allDay: $0.allDay) } ?? start
            try await gate(policy.add("Add “\(title.prefix(80))” to Calendar on \(when)"),
                           detail: [title, when, optional("location"), optional("notes")].compactMap { $0 }.joined(separator: "\n"), e)
            return try await data.addEvent(title: title, start: start, end: optional("end"), location: optional("location"), notes: optional("notes"), calendar: optional("calendar"))
        case "add_reminder":
            let title = try string("title")
            try await gate(policy.add("Add the reminder “\(title.prefix(80))”"), detail: [title, optional("due"), optional("notes")].compactMap { $0 }.joined(separator: "\n"), e)
            return try await data.addReminder(title: title, due: optional("due"), list: optional("list"), notes: optional("notes"))
        case "add_note":
            let title = try string("title"), body = a["body"] as? String ?? ""
            try await gate(policy.add("Add the note “\(title.prefix(80))” to Notes"), detail: "\(title)\n\n\(body.prefix(600))", e)
            return try await data.addNote(title: title, body: body)
        default: throw FluidActError("Unknown tool \(name)")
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
            let opened = try await NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
            return try await settled(e, "Opened \(url.deletingPathExtension().lastPathComponent)", delay: 900, pid: opened.processIdentifier)

        case "open_url":
            let (verdict, url) = policy.url(try string("url"))
            // "Allow for session" covers one site, not all links.
            try await gate(verdict, key: "url:\(url?.host ?? "")", detail: "Allowing for the session covers \(url?.host ?? "this site")", e)
            guard let url else { throw FluidActError("Bad link") }
            let before = try? mac.snapshot(usableFrontApp())
            _ = try await NSWorkspace.shared.open(url, configuration: NSWorkspace.OpenConfiguration())
            return try await settled(e, "Opened \(url.absoluteString)", delay: 1500, before: before)

        case "click", "type_text", "press_key", "scroll", "wait":
            let (done, delay) = try await act(name, a, e)
            return try await settled(e, done, delay: delay)

        case "calendar_events", "add_calendar_event", "reminders", "add_reminder", "find_contact", "add_note", "find_notes":
            return .text(try await appData(name, a, e))

        case "remember":
            guard config.memory else { return .text("Memory is turned off in Settings > Memory, so nothing was saved.") }
            let note = try Memory.remember(try string("note"))
            return .text("Saved: \(note)")

        case "forget":
            guard config.memory else { return .text("Memory is turned off in Settings > Memory.") }
            let n = try Memory.forget(try string("text"))
            return .text(n == 0 ? "No note contains that." : "Deleted \(n) note\(n == 1 ? "" : "s").")

        case "choose_menu":
            let path = try string("path").split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            try mac.requireControl()
            let app = try usableFrontApp()
            switch try mac.menuTarget(app, path: path) {
            case .menu(let title, let items):
                return .text(items.isEmpty ? "\(title) has no commands" : "\(title):\n" + items.joined(separator: "\n"))
            case .command(let item, let title):
                if previewOnly {
                    onActivity?("Would do: Choosing \(path.joined(separator: " > "))")
                    audit(name, a, outcome: "preview")
                    return .text("Preview mode is on, so this was NOT done. Tell the user what you would do, without claiming it happened.")
                }
                try await gate(policy.menu(title, app: app.localizedName ?? "the app"), detail: path.joined(separator: " > "), e)
                try await ready(e, expecting: app.processIdentifier)
                let confirmed = try mac.press(item)
                let done = "Chose \(path.joined(separator: " > "))" + (confirmed ? "" : ". The app was busy and didn't confirm it, which usually means it is still doing it, such as opening a window. Check the window below before trying again.")
                return try await settled(e, done, delay: confirmed ? 400 : 1500)
            }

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
