import AppKit
import Carbon.HIToolbox
import FluidActCore
import SwiftUI

/// Floats above other apps without activating, so the app being controlled stays in front.
final class Panel: NSPanel {
    var acceptsKeys = false
    override var canBecomeKey: Bool { acceptsKeys }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .leftMouseDown, !acceptsKeys { acceptsKeys = true; makeKey() }
        super.sendEvent(event)
    }
    func releaseKeys() {
        guard acceptsKeys || isKeyWindow else { return }
        acceptsKeys = false
        if isKeyWindow { orderOut(nil); orderFrontRegardless() }
    }
}

@MainActor
final class Model: ObservableObject {
    struct Line: Identifiable { enum Kind { case user, assistant, activity, error }; let id = UUID(); let kind: Kind; var text: String }
    struct Pending { let id = UUID(); let request: ApprovalRequest; let reply: CheckedContinuation<Decision, Never> }
    @Published var lines: [Line] = []
    @Published var busy = false
    @Published var draft = ""
    @Published var pending: Pending?
    @Published var missing: [String] = []
    @Published var preview = false
    @Published var name = Config.defaultName
    @Published var naming = false
    var rename: (String) -> Void = { _ in }
    @Published var listening = false
    /// Listen again after each spoken reply.
    @Published var conversing = false
    /// The request, and whether it was spoken.
    var submit: (String, Bool) -> Void = { _, _ in }
    var talk: () -> Void = {}
    var stop: () -> Void = {}

    func add(_ kind: Line.Kind, _ text: String) {
        if kind == .assistant, let last = lines.last, last.kind == .assistant { lines[lines.count - 1].text += text }
        else { lines.append(Line(kind: kind, text: text)) }
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
    }
    var answered: () -> Void = {}
    func answer(_ d: Decision) {
        guard let p = pending else { return }
        pending = nil
        answered()
        p.reply.resume(returning: d)
    }
    func refreshPermissions() {
        missing = (Mac.canControl ? [] : ["Accessibility"]) + (Mac.canSee ? [] : ["Screen Recording"])
    }
}

final class PanelApprover: Approver {
    let model: Model
    var show: () -> Void = {}
    init(model: Model) { self.model = model }
    func approve(_ request: ApprovalRequest) async -> Decision { await ask(request) }
    @MainActor private func ask(_ request: ApprovalRequest) async -> Decision {
        return await withCheckedContinuation { c in
            model.answer(.deny)
            let pending = Model.Pending(request: request, reply: c)
            model.pending = pending
            show()
            // No answer means no.
            DispatchQueue.main.asyncAfter(deadline: .now() + 120) { [model] in
                if model.pending?.id == pending.id {
                    model.add(.activity, "Not approved: no answer within 2 minutes.")
                    model.answer(.deny)
                }
            }
        }
    }
    func cancelPending() { Task { @MainActor in model.answer(.deny) } }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let model = Model()
    private var panel: Panel!
    private var status: NSStatusItem!
    private var tools: Tools?
    private var brain: Brain?
    private var server: MCPServer?
    private var stopKey: StopKey?
    private var timer: Timer?
    private let listener = Listener()
    private let speaker = Speaker()
    /// The approval the microphone is open for. An answer never applies to a different one.
    private var approvalHeard: UUID?
    private var unclearAnswers = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 360),
                      styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "FluidAct"
        panel.titlebarAppearsTransparent = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: PanelView(model: model))
        if let s = NSScreen.main?.visibleFrame { panel.setFrameTopLeftPoint(NSPoint(x: s.maxX - 440, y: s.maxY - 20)) }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "FluidAct")
        let menu = NSMenu()
        menu.addItem(withTitle: "Show FluidAct (⌥Space)", action: #selector(show), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Talk (⌥⇧Space)", action: #selector(talk), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Stop Everything (Esc Esc)", action: #selector(stopAll), keyEquivalent: "").target = self
        model.preview = UserDefaults.standard.bool(forKey: "preview")
        let previewItem = menu.addItem(withTitle: "Preview Only", action: #selector(togglePreview), keyEquivalent: "")
        previewItem.target = self
        previewItem.state = model.preview ? .on : .off
        menu.addItem(withTitle: "Change Name…", action: #selector(changeName), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Grant Permissions…", action: #selector(permissions), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu

        startEngine()
        registerHotKey()
        model.refreshPermissions()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.model.refreshPermissions()
                _ = self?.stopKey?.isReady   // starts listening once permission is granted
            }
        }
        show()
    }

    private func startEngine() {
        do {
            let config = try Config.load()
            setName(config.name)
            model.naming = config.assistantName == nil
            model.rename = { [weak self] in self?.rename($0) }
            let approver = PanelApprover(model: model)
            approver.show = { [weak self] in
                self?.panel.orderFrontRegardless()
                if self?.model.conversing == true { self?.askAloud() }
            }
            model.answered = { [weak self] in
                guard let self else { return }
                self.speaker.skip()
                if self.approvalHeard != nil {
                    self.approvalHeard = nil
                    self.listener.cancel()
                    self.model.listening = false
                    self.model.draft = ""
                    self.showListening(false)
                }
            }
            let tools = Tools(config: config, approver: approver)
            tools.onActivity = { [weak self] t in Task { @MainActor in self?.model.add(.activity, t) } }
            tools.beforeInput = { [weak self] in await MainActor.run { self?.panel.releaseKeys() } }
            let stopKey = StopKey { [weak self] in DispatchQueue.main.async { self?.stopAll() } }
            self.stopKey = stopKey
            _ = stopKey.isReady
            tools.stopKeyReady = { stopKey.isReady }
            tools.previewOnly = model.preview
            let server = try MCPServer(tools: tools)
            brain = Brain(config: config, server: server) { [weak self] event in
                DispatchQueue.main.async {
                    guard let self else { return }
                    switch event {
                    case .text(let t):
                        self.model.add(.assistant, t)
                        self.speaker.stream(t)
                    case .finished(let error):
                        self.model.busy = false
                        // After an interruption we are already listening, so the conversation goes on.
                        if error != nil, !self.model.listening { self.model.conversing = false }
                        self.speaker.finish()
                        if let error { self.model.add(.error, error) }
                    }
                }
            }
            self.tools = tools; self.server = server
            brain?.prepare()
            model.submit = { [weak self] text, spoken in
                guard let self else { return }
                if !spoken { self.model.conversing = false }
                self.speaker.begin(enabled: spoken)
                self.model.add(.user, text)
                self.model.busy = true
                self.panel.releaseKeys()
                self.brain?.send(text)
            }
            model.stop = { [weak self] in self?.stopAll() }
            model.talk = { [weak self] in self?.talk() }
            listener.onText = { [weak self] in self?.model.draft = $0 }
            listener.onEnd = { [weak self] text, error in
                guard let self else { return }
                self.model.listening = false
                self.model.draft = ""
                self.showListening(false)
                if let id = self.approvalHeard {
                    self.approvalHeard = nil
                    self.handleApproval(id, text, error)
                } else if let error { self.model.conversing = false; self.model.add(.error, error) }
                else if text.isEmpty || endsConversation(text, name: self.model.name) {
                    self.model.conversing = false
                    self.model.add(.activity, "Stopped listening. Press ⌥⇧Space to talk again.")
                } else { self.model.submit(text, true) }
            }
            speaker.onDone = { [weak self] in
                // A short gap keeps the end of the reply out of the next recording.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    guard let self, self.model.conversing, !self.model.listening, !self.model.busy else { return }
                    self.listen()
                }
            }
        } catch {
            model.add(.error, "Could not start: \(error.localizedDescription)")
        }
    }

    @objc func show() {
        panel.acceptsKeys = true
        panel.makeKeyAndOrderFront(nil)
    }
    @objc func stopAll() {
        listener.cancel(); speaker.silence()
        model.listening = false; model.conversing = false; approvalHeard = nil
        showListening(false)
        tools?.stopAll(); brain?.stop(); brain?.prepare()
    }

    /// Starts listening, or sends what was said so far. Talking over FluidAct interrupts it but keeps coding tasks going.
    @objc func talk() {
        if model.listening { listener.finish(); return }
        guard brain != nil else { return }
        if model.pending?.request.clickOnly == true { model.add(.activity, "This one needs a click on Allow or Deny."); return }
        if model.pending != nil { speaker.skip(); unclearAnswers = 0; hearApproval(); return }
        speaker.silence()
        if model.busy { tools?.stopAll(includingTasks: false); brain?.stop(); brain?.prepare() }
        model.conversing = true
        listen()
    }

    private func askAloud() {
        guard let p = model.pending else { return }
        unclearAnswers = 0
        if p.request.clickOnly { speaker.say("\(p.request.title.prefix(140)). This one needs a click."); return }
        speaker.ask("\(p.request.title.prefix(140)). Check the panel, then say approved, or no.") { [weak self] in self?.hearApproval(after: p.id) }
    }

    /// Opens the microphone for an answer, after a short gap so FluidAct doesn't hear its own question.
    private func hearApproval(after asked: UUID? = nil) {
        guard let id = asked ?? model.pending?.id else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.model.pending?.id == id, !self.model.listening else { return }
            self.approvalHeard = id
            self.listen()
        }
    }

    private func handleApproval(_ id: UUID, _ text: String, _ error: String?) {
        guard let p = model.pending, p.id == id, !p.request.clickOnly else { return }
        if let error { model.add(.error, error); return }
        switch approvalAnswer(text, name: model.name) {
        case true?: model.add(.activity, "Approved by voice: “\(text)”"); model.answer(.once)
        case false?: model.add(.activity, "Declined by voice: “\(text)”"); model.answer(.deny)
        case nil:
            unclearAnswers += 1
            if text.isEmpty || unclearAnswers > 2 || !model.conversing {
                model.add(.activity, "Not approved yet. Use the buttons, or press ⌥⇧Space and say “approved” or “no”.")
            } else {
                model.add(.activity, "Unclear answer: “\(text)”")
                speaker.ask("I didn't get a clear answer. Say approved, or no.") { [weak self] in self?.hearApproval(after: id) }
            }
        }
    }

    private func listen() {
        panel.orderFrontRegardless()
        model.draft = ""
        model.listening = true
        showListening(true)
        listener.start()
    }

    private func showListening(_ on: Bool) {
        status.button?.image = NSImage(systemSymbolName: on ? "mic.fill" : "sparkle",
                                       accessibilityDescription: on ? "\(model.name) is listening" : "FluidAct")
        if on { NSSound(named: "Tink")?.play() }
    }
    @objc func permissions() { Mac.requestPermissions() }

    @objc private func changeName() { model.naming = true; show() }

    private func setName(_ name: String) { model.name = name; listener.name = name }

    private func rename(_ name: String) {
        guard !model.busy else { model.add(.error, "Wait for this request to finish, then change the name."); return }
        do {
            var config = try Config.load()   // keeps any edits made to the file since launch
            config.assistantName = name
            try config.save()
            setName(name)
            model.naming = false
            brain?.update(config)
            model.add(.activity, "You can call me \(name).")
        } catch { model.add(.error, "Could not save the name: \(error.localizedDescription)") }
    }

    @objc private func togglePreview(_ item: NSMenuItem) {
        model.preview.toggle()
        tools?.previewOnly = model.preview
        item.state = model.preview ? .on : .off
        UserDefaults.standard.set(model.preview, forKey: "preview")
    }

    private func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                              MemoryLayout<EventHotKeyID>.size, nil, &id)
            let me = Unmanaged<AppDelegate>.fromOpaque(context!).takeUnretainedValue()
            DispatchQueue.main.async {
                if id.id == 2 { me.talk() } else if me.panel.isKeyWindow { me.panel.orderOut(nil) } else { me.show() }
            }
            return noErr
        }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
        for (id, modifiers, name) in [(1, optionKey, "⌥Space"), (2, optionKey | shiftKey, "⌥⇧Space")] {
            var ref: EventHotKeyRef?
            let rc = RegisterEventHotKey(UInt32(kVK_Space), UInt32(modifiers), EventHotKeyID(signature: 0x4A525653, id: UInt32(id)),
                                         GetApplicationEventTarget(), 0, &ref)
            if rc != noErr { model.add(.error, "\(name) is used by another app. Use the menu bar icon instead.") }
        }
    }

    func applicationWillTerminate(_ n: Notification) { listener.cancel(); tools?.stopAll(); brain?.stop(); server?.close() }
}
