#if DEBUG
import ApplicationServices
import FluidActCore
import SwiftUI

/// `FluidAct --self-test`: aims at the app's own panel from a background thread, as a click on something underneath it does.
@MainActor func selfTest() {
    setlinebuf(stdout)
    print("accessibility:", AXIsProcessTrusted())
    NSApp.setActivationPolicy(.accessory)
    NSApp.finishLaunching()
    /// Runs the app for a moment, handling events as it normally would.
    func live(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        while let e = Optional(NSApp.nextEvent(matching: .any, until: min(end, Date().addingTimeInterval(0.02)), inMode: .default, dequeue: true)), Date() < end { if let e { NSApp.sendEvent(e) } }
    }
    let m = Model()
    let panel = NSPanel(contentRect: NSRect(x: 300, y: 300, width: 420, height: 540), styleMask: [.nonactivatingPanel, .titled, .fullSizeContentView], backing: .buffered, defer: false)
    panel.level = .floating; panel.contentView = NSHostingView(rootView: PanelView(model: m)); panel.orderFrontRegardless()
    live(1)
    let p = CGPoint(x: panel.frame.midX, y: NSScreen.screens[0].frame.maxY - panel.frame.midY)
    var finished = 0, answers: [String: Int] = [:]
    for i in 0..<20 {
        m.add(.activity, "Step \(i)"); m.add(.assistant, "Reply \(i)"); m.yolo.toggle()
        Thread.detachNewThread {
            let what = Mac.whatIsAt(p)
            DispatchQueue.main.async { finished += 1; answers[what, default: 0] += 1 }
        }
        live(0.1)
    }
    live(3)
    print("answers:", answers)
    print("checks finished: \(finished) of 20")
}

/// `FluidAct --look-stats <app>`: reads an app's window as the look tool does, and prints only counts and timing.
@MainActor func lookStats(_ name: String) {
    setlinebuf(stdout)
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else { print("not running"); return }
    let mac = Mac()
    // Every element's role in the focused window, breadth first, without any text.
    func census() -> String {
        let root = AXUIElementCreateApplication(app.processIdentifier)
        var w: CFTypeRef?
        AXUIElementCopyAttributeValue(root, kAXFocusedWindowAttribute as CFString, &w)
        guard let w else { return "no window" }
        var queue = [w as! AXUIElement], roles: [String: Int] = [:], n = 0, webDepth = -1
        var depthOf = [0]
        while !queue.isEmpty, n < 20000 {
            let e = queue.removeFirst(), d = depthOf.removeFirst(); n += 1
            var r: CFTypeRef?; AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &r)
            let role = r as? String ?? "?"; roles[role, default: 0] += 1
            if role == "AXWebArea", webDepth < 0 { webDepth = d }
            var c: CFTypeRef?; AXUIElementCopyAttributeValue(e, kAXChildrenAttribute as CFString, &c)
            for child in (c as? [AXUIElement]) ?? [] { queue.append(child); depthOf.append(d + 1) }
        }
        return "\(n) elements, first web area at depth \(webDepth): " + roles.sorted { $0.value > $1.value }.prefix(12).map { "\($0.key) \($0.value)" }.joined(separator: ", ")
    }
    for round in 1...3 {
        if round > 1 { RunLoop.main.run(until: Date().addingTimeInterval(1.5)) }
        print("  census:", census())
        let start = Date()
        let text = (try? mac.snapshot(app)) ?? "failed"
        let lines = text.split(separator: "\n")
        var roles: [String: Int] = [:]
        for l in lines where l.hasPrefix("[") { roles[String(l.split(separator: " ").dropFirst().first ?? ""), default: 0] += 1 }
        print("round \(round): \(Int(Date().timeIntervalSince(start) * 1000)) ms, \(lines.count) lines, cut short: \(text.contains("cut short")), few: \(text.contains("few readable"))")
        print("  roles:", roles.sorted { $0.value > $1.value }.prefix(10).map { "\($0.key) \($0.value)" }.joined(separator: ", "))
    }
}

/// `FluidAct --menu <app> <path>`: lists a menu as choose_menu would, without choosing anything.
@MainActor func menuStats(_ name: String, _ path: String) {
    guard let app = NSWorkspace.shared.runningApplications.first(where: { $0.localizedName == name }) else { print("not running"); return }
    let parts = path.split(separator: ">").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    do {
        switch try Mac().menuTarget(app, path: parts) {
        case .menu(let title, let items): print("\(title):\n" + items.joined(separator: "\n"))
        case .command(_, let title): print("would choose: \(title)")
        }
    } catch { print("error:", error.localizedDescription) }
}

/// `FluidAct --render <folder>`: draws each screen to a picture, to check the design without opening the app.
@MainActor func renderScreens(_ folder: String) {
    func picture<V: View>(_ name: String, _ size: NSSize, dark: Bool, _ view: V, frameless: Bool = false) {
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), styleMask: frameless ? [.borderless] : [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height).background(dark ? Color(white: 0.15) : Color(white: 0.96)))
        w.contentView = host
        w.setContentSize(size)
        w.orderBack(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: folder + "/\(name).png"))
        w.orderOut(nil)
    }
    func model(_ edit: (Model) -> Void = { _ in }) -> Model {
        let m = Model()
        m.name = "Fia"; m.settings.provider = .claudeCode; m.settings.assistantName = "Fia"; m.waiting = true; m.wakeOn = true
        edit(m)
        return m
    }
    let chat: (Model) -> Void = { m in
        m.add(.user, "Open Calculator and work out 18% of 2,450")
        for t in ["Reading the window", "Opening Calculator", "Doing 7 steps", "Reading the window"] { m.add(.activity, t) }
        m.add(.assistant, "\n"); m.add(.assistant, "18% of 2,450 is 441. Calculator is open with the result.")
        m.add(.user, "Now check what changed in my project")
        m.add(.activity, "$ git status --short")
        m.busy = true; m.waiting = false
    }
    let p = NSSize(width: 420, height: 540), s = NSSize(width: 700, height: 560)
    picture("welcome-dark", p, dark: true, PanelView(model: model()))
    picture("welcome-light", p, dark: false, PanelView(model: model()))
    picture("wake-off", p, dark: true, PanelView(model: model { $0.name = "Barnaby"; $0.wakeOn = false; $0.waiting = false; $0.settings.provider = .chatgpt; $0.usingPlan = true }))
    picture("long-name", NSSize(width: 380, height: 540), dark: true, PanelView(model: model { $0.name = "Barnaby" }))
    // The pill handles the mouse itself, so check that too.
    do {
        var log: [String] = []
        let m = model { $0.busy = true; $0.waiting = false }
        m.expand = { log.append("open") }; m.stop = { log.append("stop") }
        let pill = PillPanel(model: m)
        pill.fit(topRight: NSPoint(x: 600, y: 600)); pill.orderFrontRegardless()
        func mouse(_ t: NSEvent.EventType, _ x: CGFloat) {
            pill.sendEvent(NSEvent.mouseEvent(with: t, location: NSPoint(x: x, y: 15), modifierFlags: [], timestamp: 0, windowNumber: pill.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!)
        }
        mouse(.leftMouseDown, 20); mouse(.leftMouseUp, 20)
        mouse(.leftMouseDown, pill.frame.width - 15); mouse(.leftMouseUp, pill.frame.width - 15)
        let before = pill.frame
        m.busy = false; m.note = "A much longer reply that needs two lines to fit inside the small pill on screen."
        RunLoop.main.run(until: Date().addingTimeInterval(0.2)); pill.fit()
        print("pill:", log, "corner kept:", pill.frame.maxX == before.maxX && pill.frame.maxY == before.maxY, before.size, pill.frame.size)
        pill.fit(topRight: NSPoint(x: 5, y: 5)); print("kept on screen:", NSScreen.main!.visibleFrame.contains(pill.frame))
        pill.orderOut(nil)
    }
    // The README's pictures: real features, no errors, all dark and the same size as the panel.
    picture("readme-chat", p, dark: true, PanelView(model: model { m in
        m.add(.user, "What's on my calendar tomorrow?")
        m.add(.activity, "Checking Calendar")
        m.add(.assistant, "Tomorrow you have the design review at 10:00 and lunch with Priya at 13:00.")
        m.add(.user, "Remind me to send her the slides at 5 pm")
        m.add(.activity, "Adding the reminder “Send Priya the slides”")
        m.add(.assistant, "\n"); m.add(.assistant, "Done. I'll remind you tomorrow at 17:00.")
    }))
    // A banner for the top of the README, the same size as GitHub's social preview.
    let chatModel = model { m in
        m.add(.user, "What's on my calendar tomorrow?")
        m.add(.activity, "Checking Calendar")
        m.add(.assistant, "Tomorrow you have the design review at 10:00 and lunch with Priya at 13:00.")
        m.add(.user, "Remind me to send her the slides at 5 pm")
        m.add(.activity, "Adding the reminder “Send Priya the slides”")
        m.add(.assistant, "\n"); m.add(.assistant, "Done. I'll remind you tomorrow at 17:00.")
    }
    let banner = ZStack {
        LinearGradient(colors: [Color(red: 0.05, green: 0.09, blue: 0.11), Color(red: 0.03, green: 0.20, blue: 0.21)], startPoint: .topLeading, endPoint: .bottomTrailing)
        Circle().fill(Theme.accent.opacity(0.16)).frame(width: 460).blur(radius: 110).offset(x: 300, y: 0)
        HStack(alignment: .center, spacing: 56) {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 14) {
                    Drop(color: Color(red: 0.36, green: 0.80, blue: 0.76), moving: false).frame(width: 46, height: 46)
                    Text("FluidAct").font(.system(size: 50, weight: .bold))
                }
                Text("The open-source alternative to\nOpenAI Skydive for macOS").font(.system(size: 27, weight: .semibold)).foregroundStyle(.white.opacity(0.92))
                Text("Say “Hey” and a name you choose. It uses your apps, Calendar and Notes, runs terminal commands and hands coding to Claude Code or Codex.")
                    .font(.system(size: 17)).foregroundStyle(.white.opacity(0.65)).fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    ForEach(["ChatGPT", "Claude", "Gemini", "Claude Code", "Apache 2.0"], id: \.self) { t in
                        Text(t).font(.system(size: 13, weight: .medium)).padding(.horizontal, 10).padding(.vertical, 5)
                            .background(.white.opacity(0.08), in: Capsule()).overlay(Capsule().strokeBorder(.white.opacity(0.15)))
                    }
                }.padding(.top, 6)
            }
            .frame(width: 500, alignment: .leading)
            ZStack(alignment: .bottomLeading) {
                PanelView(model: chatModel).frame(width: 400, height: 520)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.12)))
                    .shadow(color: .black.opacity(0.5), radius: 30, y: 14)
                PillView(model: model { $0.waiting = false; $0.listening = true; $0.meter.show(0.5); $0.meter.show(1) })
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
                    .offset(x: -96, y: -150)
            }
        }
        .foregroundStyle(.white)
    }
    picture("readme-banner", NSSize(width: 1280, height: 640), dark: true, banner, frameless: true)
    func row(_ caption: String, _ edit: @escaping (Model) -> Void) -> some View {
        HStack {
            Text(caption).font(.callout).foregroundStyle(.secondary)
            Spacer()
            PillView(model: model(edit))
        }
    }
    picture("readme-pills", p, dark: true, VStack(alignment: .leading, spacing: 22) {
        Text("Minimized").font(.title2.weight(.semibold))
        Text("A small pill shows what it is doing. Click it to open the panel.").font(.callout).foregroundStyle(.secondary).padding(.bottom, 8)
        row("Waiting") { _ in }
        row("Listening") { $0.waiting = false; $0.listening = true; $0.meter.show(0.5); $0.meter.show(1) }
        row("Working") { $0.waiting = false; $0.busy = true }
        row("Replying") { $0.note = "Lunch with Priya is at 13:00 tomorrow." }
        row("Paused") { $0.waiting = false; $0.wakePause = .away }
        Spacer()
    }.padding(28))
    picture("pills", NSSize(width: 420, height: 400), dark: true, VStack(alignment: .trailing, spacing: 14) {
        PillView(model: model())
        PillView(model: model { $0.waiting = false; $0.wakeOn = false })
        PillView(model: model { $0.waiting = false; $0.listening = true })
        PillView(model: model { $0.waiting = false; $0.listening = true; $0.meter.show(0.3) })
        PillView(model: model { $0.waiting = false; $0.listening = true; $0.meter.show(0.5); $0.meter.show(1) })
        PillView(model: model { $0.waiting = false; $0.busy = true })
        PillView(model: model { $0.note = "18% of 2,450 is 441. Calculator is open with the result, and I left the window in front for you." })
    })
    picture("chat-dark", p, dark: true, PanelView(model: model(chat)))
    picture("chat-light", p, dark: false, PanelView(model: model { chat($0); $0.busy = false; $0.yolo = true; $0.add(.error, "The connection to Claude was lost. Try again.") }))
    picture("setup-ai", p, dark: true, PanelView(model: model { $0.choosingProvider = true; $0.settings.provider = nil }))
    picture("wake", p, dark: true, PanelView(model: model { $0.training = [["hey fia"]]; $0.listening = true; $0.waiting = false }))
    picture("yolo", p, dark: true, PanelView(model: model { $0.confirmingYolo = true }))
    Task { @MainActor in }
    let asking = model(chat)
    Task { @MainActor in
        _ = await withCheckedContinuation { c in
            asking.pending = .init(request: ApprovalRequest(title: "Run a command with FULL ACCESS to your files and the internet", detail: "git push origin main", allowsSession: true, clickOnly: true), reply: c)
        }
    }
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    picture("approval", p, dark: true, PanelView(model: asking))
    asking.answer(.deny)
    for p in [Provider.chatgpt, .anthropic, .gemini] {
        picture("chooser-\(p.rawValue)", NSSize(width: 460, height: 420), dark: true, ProviderChooser(model: model { $0.hasKey = true; $0.chatGPT = .init(email: "you@example.com", signedIn: true, known: true) }, open: p).padding())
    }
    picture("settings-voice-paused", s, dark: true, SettingsView(model: model { $0.settingsTab = .voice; $0.wakePause = .microphone("zoom.us") }))
    picture("pill-paused", NSSize(width: 420, height: 120), dark: true, PillView(model: model { $0.waiting = false; $0.wakePause = .away }))
    for t in SettingsTab.allCases { picture("settings-\(t.rawValue.lowercased())", s, dark: t != .general, SettingsView(model: model { $0.settingsTab = t; $0.settings.blockedApps = ["com.apple.MobileSMS"] })) }
}
#endif
