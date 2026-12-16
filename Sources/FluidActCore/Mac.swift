import AppKit
import ApplicationServices
import ScreenCaptureKit

private struct Key: Hashable {
    let element: AXUIElement
    static func == (a: Key, b: Key) -> Bool { CFEqual(a.element, b.element) }
    func hash(into h: inout Hasher) { h.combine(CFHash(element)) }
}

struct Node {
    var role = "", subrole = "", label = "", value = ""
    var frame = CGRect.zero
    var enabled = true, focused = false
    var children: [AXUIElement] = []
}

/// Reads and controls apps. Calls are serialised by `Tools`.
public final class Mac {
    private var ids: [Key: Int] = [:]
    private var elements: [Int: AXUIElement] = [:]
    private var nextID = 1
    /// Browsers already asked to expose their pages.
    private var pagesOn = Set<pid_t>()
    private var shot: (frame: CGRect, scale: CGFloat, taken: Date, pid: pid_t?)?
    private let source: CGEventSource? = {
        let s = CGEventSource(stateID: .combinedSessionState)
        s?.userData = StopKey.tag
        return s
    }()

    public init() {}

    public static var canControl: Bool { AXIsProcessTrusted() }
    public static var canSee: Bool { CGPreflightScreenCaptureAccess() }
    public static func requestPermissions() {
        if !canControl {
            AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue(): true] as CFDictionary)
        }
        if !canSee {
            // macOS shows this prompt once per app signature. After a denial, or after a rebuild with a new
            // ad-hoc signature, it does nothing, so always take the user to the right page as well.
            CGRequestScreenCaptureAccess()
            openScreenRecordingSettings()
        }
    }

    public static func openScreenRecordingSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
    }

    func requireControl() throws {
        if !Mac.canControl {
            throw FluidActError("Accessibility permission is missing. Ask the user to enable FluidAct in System Settings > Privacy & Security > Accessibility.")
        }
    }

    func frontApp() throws -> NSRunningApplication {
        guard let app = NSWorkspace.shared.frontmostApplication else { throw FluidActError("No app is in front") }
        return app
    }

    // MARK: Accessibility

    private static let attributes = [kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute,
                                     kAXValueAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute,
                                     kAXFocusedAttribute, kAXChildrenAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute]

    func node(_ e: AXUIElement) -> Node? {
        var raw: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(e, Mac.attributes as CFArray, AXCopyMultipleAttributeOptions(), &raw) == .success,
              let v = raw as? [AnyObject], v.count == Mac.attributes.count else { return nil }
        func str(_ i: Int) -> String { (v[i] as? String) ?? "" }
        var n = Node()
        n.role = str(0); n.subrole = str(1)
        n.label = [str(2), str(3), str(11), str(10)].first { !$0.isEmpty } ?? ""
        if n.subrole == (kAXSecureTextFieldSubrole as String) { n.value = "(hidden)" }
        else if let s = v[4] as? String { n.value = s }
        else if let num = v[4] as? NSNumber { n.value = num.stringValue }
        var p = CGPoint.zero, s = CGSize.zero
        if CFGetTypeID(v[5]) == AXValueGetTypeID() { AXValueGetValue(v[5] as! AXValue, .cgPoint, &p) }
        if CFGetTypeID(v[6]) == AXValueGetTypeID() { AXValueGetValue(v[6] as! AXValue, .cgSize, &s) }
        n.frame = CGRect(origin: p, size: s)
        n.enabled = (v[7] as? Bool) ?? true
        n.focused = (v[8] as? Bool) ?? false
        n.children = (v[9] as? [AXUIElement]) ?? []
        return n
    }

    private func attribute(_ e: AXUIElement, _ name: String) -> AXUIElement? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, name as CFString, &v) == .success, let v,
              CFGetTypeID(v) == AXUIElementGetTypeID() else { return nil }
        return (v as! AXUIElement)
    }

    private func id(for e: AXUIElement) -> Int {
        if let i = ids[Key(element: e)] { return i }
        defer { nextID += 1 }
        ids[Key(element: e)] = nextID
        elements[nextID] = e
        return nextID
    }

    private static let shown: Set<String> = [
        "AXButton", "AXLink", "AXTextField", "AXTextArea", "AXCheckBox", "AXRadioButton", "AXPopUpButton", "AXMenuButton",
        "AXComboBox", "AXSlider", "AXMenuItem", "AXTab", "AXStaticText", "AXHeading", "AXRow", "AXCell", "AXImage",
        "AXDisclosureTriangle", "AXIncrementor", "AXSwitch", "AXSearchField", "AXSheet", "AXDialog", "AXWebArea",
    ]

    /// Text outline of the app's focused window. Element numbers stay stable between snapshots.
    /// Lines of plain text in one reading of a window.
    static let textLimit = 120

    static let chromium: Set<String> = ["com.google.chrome", "com.google.chrome.beta", "com.google.chrome.canary", "com.brave.browser",
                                        "com.microsoft.edgemac", "company.thebrowser.browser", "com.vivaldi.vivaldi", "com.operasoftware.opera"]

    public func snapshot(_ app: NSRunningApplication, limit: Int = 350) throws -> String {
        try requireControl()
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        // Chromium and Electron only build their tree when asked.
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        // Chrome and other Chromium browsers expose web pages only to assistive apps, which set this.
        if Mac.chromium.contains(app.bundleIdentifier?.lowercased() ?? "") {
            AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            // The first time, Chrome takes a moment to build the page's elements.
            if !pagesOn.contains(app.processIdentifier) { pagesOn.insert(app.processIdentifier); usleep(600_000) }
        }
        guard let window = attribute(root, kAXFocusedWindowAttribute) ?? attribute(root, kAXMainWindowAttribute),
              let top = node(window) else {
            return "\(app.localizedName ?? "App") has no readable window. Take a screenshot instead."
        }
        var lines = ["App: \(app.localizedName ?? "?")  Window: \(top.label)"]
        var visited = 0, seen = Set<Int>(), truncated = false, texts = 0, textCut = false
        let deadline = Date().addingTimeInterval(2.5)

        // `parent` is the enclosing element's text: a link's text is usually repeated in a text element inside it.
        func visit(_ e: AXUIElement, _ depth: Int, _ parent: String = "") {
            visited += 1
            if lines.count >= limit || visited > 4000 || Date() > deadline || depth > 60 { truncated = true; return }
            guard let n = node(e) else { return }
            if n.frame.width > 0, n.frame.height > 0, !n.frame.intersects(top.frame) { return }
            let text = n.label.isEmpty ? n.value : n.label
            let control = !["AXStaticText", "AXImage", "AXCell", "AXRow", "AXHeading"].contains(n.role)
            // Plain text is capped, so a long page or a busy calendar doesn't push the controls out of the list.
            let repeated = !control && text == parent
            if !control, !repeated, !text.isEmpty, Mac.shown.contains(n.role) { texts += 1; if texts > Mac.textLimit { textCut = true } }
            if Mac.shown.contains(n.role), n.frame.width > 0, control || !text.isEmpty, !repeated, control || texts <= Mac.textLimit {
                let i = id(for: e); seen.insert(i)
                var line = "[\(i)] \(n.role.dropFirst(2)) \(Mac.quote(text))"
                if !n.label.isEmpty, !n.value.isEmpty, n.value != n.label { line += " value=\(Mac.quote(n.value))" }
                if !n.enabled { line += " disabled" }
                if n.focused { line += " focused" }
                lines.append(line)
            }
            if n.role == "AXButton" || n.role == "AXStaticText" { return }
            for c in n.children { visit(c, depth + 1, text.isEmpty ? parent : text) }
        }
        for c in top.children { visit(c, 0) }
        elements = elements.filter { seen.contains($0.key) }
        ids = ids.filter { seen.contains($0.value) }
        if truncated { lines.append("[list cut short; scroll or take a screenshot to see more]") }
        else if textCut { lines.append("[more text not shown; scroll, or take a screenshot to read it]") }
        if lines.count < 4 { lines.append("[few readable elements; a screenshot will show more]") }
        return lines.joined(separator: "\n")
    }

    static func quote(_ s: String) -> String {
        let flat = s.replacingOccurrences(of: "\n", with: " ")
        return "\"" + (flat.count > 160 ? flat.prefix(160) + "…" : flat) + "\""
    }

    struct Target { let point: CGPoint; let label: String; let pid: pid_t; var isTextInput = false }
    private static let textInputs: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    /// Re-reads the target just before acting, so approval is based on what is there now.
    func target(element: Int?, x: Double?, y: Double?) throws -> Target {
        try requireControl()
        if let element {
            guard let e = elements[element], let n = node(e) else {
                throw FluidActError("Element \(element) no longer exists. Call look again.")
            }
            guard n.enabled else { throw FluidActError("Element \(element) is disabled") }
            let p = CGPoint(x: n.frame.midX, y: n.frame.midY)
            let hit = try hitTest(p)
            var pid: pid_t = 0
            AXUIElementGetPid(e, &pid)
            if let hit, hit.pid != pid { throw FluidActError("Element \(element) is covered by another app's window") }
            return Target(point: p, label: [n.label, n.value, hit?.label ?? ""].filter { !$0.isEmpty }.joined(separator: " "), pid: pid,
                          isTextInput: Mac.textInputs.contains(n.role))
        }
        guard let x, let y else { throw FluidActError("Give an element number, or x and y from the last screenshot") }
        guard let shot else { throw FluidActError("Take a screenshot before using x and y") }
        guard Date().timeIntervalSince(shot.taken) < 60, shot.pid == NSWorkspace.shared.frontmostApplication?.processIdentifier
        else { throw FluidActError("The last screenshot is out of date. Take a new one.") }
        let p = CGPoint(x: shot.frame.minX + x / shot.scale, y: shot.frame.minY + y / shot.scale)
        guard shot.frame.contains(p) else { throw FluidActError("That point is outside the screenshot") }
        guard let hit = try hitTest(p) else { throw FluidActError("Could not tell which app is at that point") }
        return Target(point: p, label: hit.label, pid: hit.pid, isTextInput: hit.isTextInput)
    }

    #if DEBUG
    public static func whatIsAt(_ p: CGPoint) -> String {
        do { return try Mac().hitTest(p).map { "pid \($0.pid)" } ?? "nothing" } catch { return "own window, not touched" }
    }
    #endif

    /// FluidAct's own window is on top of what was aimed at.
    struct Covered: LocalizedError {
        let point: CGPoint
        var errorDescription: String? { "FluidAct's own window is in the way. Ask the user to move it." }
    }

    /// Asks the window server, so it is safe on any thread.
    static func ownWindowCovers(_ p: CGPoint) -> Bool {
        let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        for w in windows {   // front to back
            guard let b = w[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: b), frame.contains(p),
                  (w[kCGWindowAlpha as String] as? Double ?? 1) > 0 else { continue }
            if (w[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == getpid() { return true }
            if (w[kCGWindowLayer as String] as? Int) == 0 { return false }
        }
        return false
    }

    /// Never reaches into FluidAct's own windows: asking about those off the main thread hangs for good.
    private func hitTest(_ p: CGPoint) throws -> (label: String, pid: pid_t, isTextInput: Bool)? {
        if Mac.ownWindowCovers(p) { throw Covered(point: p) }
        var e: AXUIElement?
        guard AXUIElementCopyElementAtPosition(AXUIElementCreateSystemWide(), Float(p.x), Float(p.y), &e) == .success,
              var current = e else { return nil }
        var pid: pid_t = 0
        AXUIElementGetPid(current, &pid)
        var labels: [String] = [], isTextInput = false, control = current
        // Text inside a button is often its own element, so include the enclosing control.
        for _ in 0..<4 {
            guard let n = node(current) else { break }
            if ["AXWindow", "AXWebArea", "AXApplication"].contains(n.role) { break }
            let isText = ["AXTextArea", "AXTextField"].contains(n.role)
            isTextInput = isTextInput || isText
            labels.append(n.label)
            if !isText { labels.append(String(n.value.prefix(80))) }
            if isText || ["AXButton", "AXLink", "AXMenuItem"].contains(n.role) { control = current; break }
            guard let parent = attribute(current, kAXParentAttribute) else { break }
            current = parent
        }
        // Web pages often leave a button or card unnamed and put its name in the text inside it.
        if !isTextInput, labels.allSatisfy(\.isEmpty) { labels = textInside(control) }
        return (labels.filter { !$0.isEmpty }.joined(separator: " "), pid, isTextInput)
    }

    /// All the text in something small enough to be one button or card. Nothing if there is too much to read, as a partial answer could hide a risky word.
    private func textInside(_ e: AXUIElement) -> [String] {
        guard let top = node(e), top.frame.width * top.frame.height <= 160_000 else { return [] }
        var found: [String] = [], queue = top.children, seen = 0
        while !queue.isEmpty {
            seen += 1
            guard seen <= 40, let n = node(queue.removeFirst()) else { return [] }
            found += [n.label, n.value]
            queue += n.children
        }
        return found
    }

    // MARK: Menus

    public enum MenuTarget {
        /// A menu, with its commands, one per line.
        case menu(title: String, items: [String])
        case command(AXUIElement, title: String)
    }

    /// How menu titles are compared: "Save As…" and "save as" are the same.
    static func menuKey(_ s: String) -> String {
        s.lowercased().replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces)
    }

    /// The exact title, or else the only one that starts with what was asked for.
    static func pick(_ wanted: String, from titles: [String]) -> Int? {
        let w = menuKey(wanted), keys = titles.map(menuKey)
        if let i = keys.firstIndex(of: w) { return i }
        let starts = keys.indices.filter { keys[$0].hasPrefix(w) }
        return starts.count == 1 ? starts[0] : nil
    }

    /// Finds a menu or command in the app's menu bar by its titles. The Apple menu is never reachable.
    public func menuTarget(_ app: NSRunningApplication, path: [String]) throws -> MenuTarget {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 1)
        guard let bar = attribute(root, kAXMenuBarAttribute), let barNode = node(bar) else { throw FluidActError("\(app.localizedName ?? "This app") has no menu bar") }
        var items = Array(barNode.children.dropFirst())   // the first is the Apple menu
        var where_ = app.localizedName ?? "Menu bar", element: AXUIElement?
        for (depth, wanted) in path.enumerated() {
            let nodes = items.map { (e: $0, n: node($0)) }
            let titles = nodes.map { $0.n?.label ?? "" }
            guard let i = Mac.pick(wanted, from: titles) else {
                throw FluidActError("No “\(wanted)” in \(where_). It has: \(titles.filter { !$0.isEmpty }.joined(separator: ", "))")
            }
            element = nodes[i].e
            where_ = titles[i]
            // A menu's commands are in the one menu inside it.
            let sub = nodes[i].n?.children.first.flatMap { node($0)?.role == "AXMenu" ? $0 : nil }
            if let sub {
                items = node(sub)?.children ?? []
            } else if depth < path.count - 1 {
                throw FluidActError("“\(where_)” has no submenu")
            } else {
                items = []
            }
        }
        guard let element, !path.isEmpty, items.isEmpty else {
            let lines = items.compactMap { e -> String? in
                guard let n = node(e), !n.label.isEmpty else { return nil }
                var line = n.label
                if let key = shortcut(e) { line += "  \(key)" }
                if n.children.contains(where: { node($0)?.role == "AXMenu" }) { line += "  ›" }
                if !n.enabled { line += "  (disabled)" }
                return line
            }
            return .menu(title: where_, items: lines)
        }
        guard node(element)?.enabled != false else { throw FluidActError("“\(where_)” is disabled right now") }
        return .command(element, title: where_)
    }

    private func shortcut(_ e: AXUIElement) -> String? {
        var c: CFTypeRef?, m: CFTypeRef?
        guard AXUIElementCopyAttributeValue(e, kAXMenuItemCmdCharAttribute as CFString, &c) == .success, let char = c as? String, !char.isEmpty else { return nil }
        AXUIElementCopyAttributeValue(e, kAXMenuItemCmdModifiersAttribute as CFString, &m)
        let mods = (m as? Int) ?? 0
        return (mods & 4 != 0 ? "⌃" : "") + (mods & 2 != 0 ? "⌥" : "") + (mods & 1 != 0 ? "⇧" : "") + (mods & 8 == 0 ? "⌘" : "") + char
    }

    /// Returns false when the app was too busy to confirm, which usually means it is still carrying the command out,
    /// such as Chrome opening another profile's window.
    @discardableResult
    func press(_ e: AXUIElement) throws -> Bool {
        switch AXUIElementPerformAction(e, kAXPressAction as CFString) {
        case .success: return true
        case .cannotComplete: return false
        case let error: throw FluidActError("The app refused the menu command (accessibility error \(error.rawValue)). Call look, then try clicking it instead")
        }
    }

    struct Focus { var isSearch = false, isText = false, isMultiline = false, label = "" }

    func focus(_ app: NSRunningApplication) -> Focus {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        guard let e = attribute(root, kAXFocusedUIElementAttribute), let n = node(e) else { return Focus() }
        let l = n.label.lowercased()
        return Focus(isSearch: n.subrole == (kAXSearchFieldSubrole as String)
                        || (n.role == "AXTextField" && (l.contains("address") || l.contains("search"))),
                     isText: Mac.textInputs.contains(n.role), isMultiline: n.role == "AXTextArea",
                     label: n.subrole == (kAXSecureTextFieldSubrole as String) ? "password " + n.label : n.label)
    }

    // MARK: Input

    /// The user's own mouse and keyboard always win: wait until they pause.
    func waitForUser() async throws {
        for _ in 0..<100 {
            let idle = [CGEventType.mouseMoved, .keyDown, .leftMouseDown, .leftMouseDragged, .scrollWheel]
                .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? 1
            if idle > 0.6 { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        throw FluidActError("The user is using the mouse or keyboard, so the action was not performed")
    }

    /// Whether the user clicked, typed or scrolled after `date`. Plain mouse movement doesn't count.
    func userActed(since date: Date) -> Bool {
        let idle = [CGEventType.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]
            .map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }.min() ?? .infinity
        return idle < Date().timeIntervalSince(date)
    }

    private func post(_ e: CGEvent?) { e?.post(tap: .cgSessionEventTap) }

    func click(_ p: CGPoint, count: Int, right: Bool) {
        let button: CGMouseButton = right ? .right : .left
        post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: button))
        usleep(20_000)
        for i in 1...max(1, min(count, 3)) {
            for type in right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let e = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: p, mouseButton: button)
                e?.setIntegerValueField(.mouseEventClickState, value: Int64(i))
                post(e)
                usleep(15_000)
            }
        }
    }

    /// With `softBreaks`, line breaks are typed as Shift-Return, which adds a line instead of sending in chat apps and web forms.
    func type(_ text: String, softBreaks: Bool = false, while ok: () -> Bool) throws {
        var chunk: [UniChar] = []
        func flush() {
            guard !chunk.isEmpty else { return }
            for down in [true, false] {
                let e = CGEvent(keyboardEventSource: source, virtualKey: 0, keyDown: down)
                e?.flags = []
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: chunk)
                post(e)
            }
            chunk = []
            usleep(8_000)
        }
        for ch in text {
            guard ok() else { throw FluidActError("Stopped while typing") }
            if ch.isNewline { flush(); try press(softBreaks ? "shift+return" : "return"); continue }
            let u = Array(String(ch).utf16)
            if chunk.count + u.count > 16 { flush() }
            chunk += u
        }
        flush()
    }

    static let codes: [String: CGKeyCode] = [
        "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9, "b": 11, "q": 12, "w": 13, "e": 14,
        "r": 15, "y": 16, "t": 17, "1": 18, "2": 19, "3": 20, "4": 21, "6": 22, "5": 23, "=": 24, "9": 25, "7": 26, "-": 27,
        "8": 28, "0": 29, "]": 30, "o": 31, "u": 32, "[": 33, "i": 34, "p": 35, "return": 36, "enter": 36, "l": 37, "j": 38,
        "'": 39, "k": 40, ";": 41, "\\": 42, ",": 43, "/": 44, "n": 45, "m": 46, ".": 47, "tab": 48, "space": 49, "`": 50,
        "delete": 51, "backspace": 51, "escape": 53, "esc": 53, "forwarddelete": 117, "home": 115, "end": 119,
        "pageup": 116, "pagedown": 121, "left": 123, "right": 124, "down": 125, "up": 126,
    ]

    static func parse(_ combo: String) throws -> (CGKeyCode, CGEventFlags) {
        let parts = combo.lowercased().split(separator: "+").map(String.init)
        guard let last = parts.last, let code = codes[last] else { throw FluidActError("Unknown key \(combo)") }
        var flags: CGEventFlags = []
        for m in parts.dropLast() {
            switch m {
            case "cmd": flags.insert(.maskCommand)
            case "shift": flags.insert(.maskShift)
            case "option": flags.insert(.maskAlternate)
            case "ctrl": flags.insert(.maskControl)
            default: throw FluidActError("Unknown modifier \(m); use cmd, shift, option or ctrl")
            }
        }
        return (code, flags)
    }

    func press(_ combo: String) throws {
        let (code, flags) = try Mac.parse(combo)
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
            e?.flags = flags
            post(e)
            usleep(12_000)
        }
    }

    func scroll(at p: CGPoint?, dx: Int32, dy: Int32) {
        if let p { post(CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left)) }
        post(CGEvent(scrollWheelEvent2Source: source, units: .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
    }

    // MARK: Screenshot and apps

    /// Captures the screen the mouse is on. Blocked apps are left out of the image entirely.
    func screenshot(excluding blocked: (String?) -> Bool) async throws -> (Data, Int, Int) {
        guard Mac.canSee else {
            throw FluidActError("Screen Recording permission is missing. Ask the user to enable FluidAct in System Settings > Privacy & Security > Screen Recording.")
        }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let mouse = CGEvent(source: nil)?.location ?? .zero
        guard let display = content.displays.first(where: { $0.frame.contains(mouse) }) ?? content.displays.first
        else { throw FluidActError("No display found") }
        let hidden = content.applications.filter { blocked($0.bundleIdentifier) || $0.processID == getpid() }
        let filter = SCContentFilter(display: display, excludingApplications: hidden, exceptingWindows: [])
        let scale = min(1, 1440 / max(display.frame.width, display.frame.height))
        let c = SCStreamConfiguration()
        c.width = Int(display.frame.width * scale)
        c.height = Int(display.frame.height * scale)
        c.showsCursor = true
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: c)
        guard let jpeg = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.75])
        else { throw FluidActError("Could not encode the screenshot") }
        shot = (display.frame, scale, Date(), NSWorkspace.shared.frontmostApplication?.processIdentifier)
        return (jpeg, image.width, image.height)
    }

    /// Whether an installed or running app has exactly this name, ignoring case.
    public static func hasApp(named name: String) -> Bool {
        let wanted = name.lowercased()
        if NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName?.lowercased() == wanted }) { return true }
        guard let url = findApp(name) else { return false }
        return url.deletingPathExtension().lastPathComponent.lowercased() == wanted
    }

    static func findApp(_ name: String) -> URL? {
        let wanted = name.lowercased().replacingOccurrences(of: ".app", with: "")
        let dirs = ["/Applications", "/System/Applications", "/System/Applications/Utilities", "/Applications/Utilities",
                    NSHomeDirectory() + "/Applications", "/System/Library/CoreServices"]
        var partial: URL?
        for dir in dirs {
            for item in (try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? [] where item.hasSuffix(".app") {
                let base = item.dropLast(4).lowercased()
                let url = URL(fileURLWithPath: dir).appendingPathComponent(item)
                if base == wanted { return url }
                if partial == nil, base.contains(wanted), dir != "/System/Library/CoreServices" { partial = url }
            }
        }
        return partial ?? NSWorkspace.shared.urlForApplication(withBundleIdentifier: name)
    }
}
