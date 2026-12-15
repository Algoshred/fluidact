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

/// `FluidAct --render <folder>`: draws each screen to a picture, to check the design without opening the app.
@MainActor func renderScreens(_ folder: String) {
    func picture<V: View>(_ name: String, _ size: NSSize, dark: Bool, _ view: V) {
        let w = NSWindow(contentRect: NSRect(origin: NSPoint(x: -9000, y: -9000), size: size), styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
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
    for p in [Provider.chatgpt, .anthropic] {
        picture("chooser-\(p.rawValue)", NSSize(width: 460, height: 420), dark: true, ProviderChooser(model: model { $0.hasKey = true; $0.chatGPT = .init(email: "you@example.com", signedIn: true, known: true) }, open: p).padding())
    }
    for t in SettingsTab.allCases { picture("settings-\(t.rawValue.lowercased())", s, dark: t != .general, SettingsView(model: model { $0.settingsTab = t; $0.settings.blockedApps = ["com.apple.MobileSMS"] })) }
}
#endif
