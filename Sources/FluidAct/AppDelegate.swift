import os
import AppKit
import Carbon.HIToolbox
import Combine
import FluidActCore
import ServiceManagement
import SwiftUI
import UniformTypeIdentifiers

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
    /// Routine actions run without asking.
    @Published var yolo = false
    /// Show the card that asks whether to turn that on.
    @Published var confirmingYolo = false
    var setYolo: (Bool) -> Void = { _ in }
    @Published var name = Config.defaultName
    @Published var naming = false
    /// Show the card for choosing which AI to use.
    @Published var choosingProvider = false
    @Published var checkingKey = false
    @Published var providerProblem: String?
    /// Connects with a provider's API key; an empty one means the key already saved.
    var useKey: (Provider, String) -> Void = { _, _ in }
    var useClaudeCode: () -> Void = {}
    /// Switches to the ChatGPT account that is already signed in.
    var useChatGPT: () -> Void = {}
    var removeKey: (Provider) -> Void = { _ in }
    /// Requests are paid for by the user's ChatGPT plan.
    @Published var usingPlan = false
    /// Explain that once, after the first sign-in.
    @Published var planNotice = false
    @Published var signingIn = false
    @Published var chatGPT: ChatGPTAccount.Status?
    var signIn: (_ new: Bool) -> Void = { _ in }
    var cancelSignIn: () -> Void = {}
    var signOut: () -> Void = {}
    /// What is saved in config.json.
    @Published var settings = Config()
    /// Saves a change and applies it.
    var change: ((inout Config) -> Void) -> Void = { _ in }
    @Published var settingsTab = SettingsTab.general
    @Published var settingsProblem: String?
    var openSettings: (SettingsTab?) -> Void = { _ in }
    @Published var hasKey = false
    @Published var hasGeminiKey = false
    @Published var geminiModels: [(id: String, name: String)] = []
    @Published var chatModels: [(slug: String, name: String)] = []
    var loadChatModels: () -> Void = {}
    @Published var opensAtLogin = false
    var setOpensAtLogin: (Bool) -> Void = { _ in }
    var pickProjectFolder: () -> Void = {}
    var pickBlockedApp: () -> Void = {}
    var showLog: () -> Void = {}
    var setPreview: (Bool) -> Void = { _ in }
    var setRecognizer: (Recognizer) -> Void = { _ in }
    @Published var wakeOn = false
    /// Why the wake phrase isn't being listened for, though it is on.
    @Published var wakePause: WakePause?
    var setWake: (Bool) -> Void = { _ in }
    var newChat: () -> Void = {}
    var hide: () -> Void = {}
    /// Only the pill is on screen.
    @Published var minimized = false
    /// The latest reply, shown in the pill for a while.
    @Published var note: String?
    var minimize: () -> Void = {}
    var expand: () -> Void = {}
    /// What the assistant is doing, in a few words.
    var state: (text: String, color: Color, moving: Bool) {
        if pending != nil {
            return listening ? ("Say “approved” or “no”", Theme.listening, true) : ("Needs your approval", Theme.caution, false)
        }
        if listening { return transcribing ? ("Working out what you said", Theme.accent, true) : ("Listening", Theme.listening, true) }
        if busy { return ("Working", Theme.accent, true) }
        if conversing { return ("Replying", Theme.accent, true) }
        if waiting { return ("Say “Hey \(name)”", Theme.accent, false) }
        if wakeOn, let p = wakePause { return ("“Hey \(name)” \(p.text)", Theme.accent, false) }
        return ("Ready", Theme.accent, false)
    }
    var providerName: String {
        switch settings.provider {
        case .chatgpt: return "ChatGPT plan"
        case .anthropic: return "Claude API"
        case .gemini: return "Gemini API"
        case .claudeCode: return "Claude Code"
        case nil: return "Choose an AI"
        }
    }
    /// Listening only for the wake phrase.
    @Published var waiting = false
    /// What was heard so far while learning the wake phrase; nil when not learning it.
    @Published var training: [[String]]?
    var cancelTraining: () -> Void = {}
    /// Show the card that offers to set up the wake phrase.
    @Published var offeringWake = false
    /// Why the last attempt to learn it failed.
    @Published var wakeProblem: String?
    var train: () -> Void = {}
    var declineWake: () -> Void = {}
    var rename: (String) -> Void = { _ in }
    @Published var listening = false
    let meter = Meter()
    /// Whisper is working on what was said. Only means something while `listening`.
    @Published var transcribing = false
    /// Why Whisper isn't in use yet, though it was chosen.
    @Published var whisperStatus: String?
    /// How much of the Whisper model has been downloaded, from 0 to 1.
    @Published var whisperProgress: Double?
    /// Listen again after each spoken reply.
    @Published var conversing = false
    /// The request, and whether it was spoken.
    var submit: (String, Bool) -> Void = { _, _ in }
    var talk: () -> Void = {}
    var stop: () -> Void = {}

    func add(_ kind: Line.Kind, _ text: String) {
        if kind == .assistant, let last = lines.last, last.kind == .assistant { lines[lines.count - 1].text += text }
        else { lines.append(Line(kind: kind, text: text)) }
        if kind == .error { showNote(text) }
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
    }
    func showNote(_ text: String) {
        let text = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard minimized, !text.isEmpty else { return }
        note = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in if self?.note == text { self?.note = nil } }
    }
    var answered: () -> Void = {}
    func answer(_ d: Decision) {
        guard let p = pending else { return }
        pending = nil
        answered()
        p.reply.resume(returning: d)
    }
    func refreshPermissions() {
        let now = (Mac.canControl ? [] : ["Accessibility"]) + (Mac.canSee ? [] : ["Screen Recording"])
        if now != missing { missing = now }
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
    private var pill: PillPanel!
    /// Opened only to ask for approval, so it goes back to the pill after the answer.
    private var expandedToAsk = false
    /// Minimized only to get out of the way, so it opens again when the work is done.
    private var steppedAside = false
    private var status: NSStatusItem!
    private var tools: Tools?
    private var brain: Planner?
    /// The last request done without the model, for "again" and "more".
    private var lastInstant: Instant? {
        didSet { let context = (model.name, lastInstant); instantContext.withLock { $0 = context } }
    }
    /// The name and last instant command, for the listeners, which check what they hear off the main thread.
    private nonisolated let instantContext = OSAllocatedUnfairLock<(String, Instant?)>(initialState: ("", nil))
    /// What was done without the model since its last turn, so it knows on the next one.
    private var doneInstantly: [String] = []
    private var signInTask: Task<Void, Never>?
    private var stopKey: StopKey?
    private var timer: Timer?
    private let listener = Listener()
    private let speaker = Speaker()
    private let whisper = Whisper()
    /// Whisper was just chosen, so say when it is ready.
    private var announceWhisper = false
    private let wake = WakeListener()
    private var wakeItem: NSMenuItem!
    private var yoloItem: NSMenuItem!
    private var previewItem: NSMenuItem!
    private var settingsWindow: NSWindow?
    /// The app that was in front before Settings opened.
    private var appBefore: NSRunningApplication?
    private var wakeOn = false { didSet { if model.wakeOn != wakeOn { model.wakeOn = wakeOn } } }
    private var wakePhrases: [String] = []
    private var screenLocked = false
    private var changes: AnyCancellable?
    /// The approval the microphone is open for. An answer never applies to a different one.
    private var approvalHeard: UUID?
    private var unclearAnswers = 0

    func applicationDidFinishLaunching(_ n: Notification) {
        panel = Panel(contentRect: NSRect(x: 0, y: 0, width: 420, height: 540),
                      styleMask: [.nonactivatingPanel, .titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        panel.title = "FluidAct"
        panel.titlebarAppearsTransparent = true
        panel.titleVisibility = .hidden
        for b in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(b)?.isHidden = true }
        panel.isMovableByWindowBackground = true
        panel.contentMinSize = NSSize(width: 380, height: 380)
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = NSHostingView(rootView: PanelView(model: model))
        pill = PillPanel(model: model)
        model.minimize = { [weak self] in self?.minimize() }
        model.expand = { [weak self] in self?.show() }
        if let s = NSScreen.main?.visibleFrame { panel.setFrameTopLeftPoint(NSPoint(x: s.maxX - 440, y: s.maxY - 20)) }

        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        status.button?.image = NSImage(systemSymbolName: "sparkle", accessibilityDescription: "FluidAct")
        let menu = NSMenu()
        menu.addItem(withTitle: "Show FluidAct (⌥Space)", action: #selector(show), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Talk (⌥⇧Space)", action: #selector(talk), keyEquivalent: "").target = self
        wakeItem = menu.addItem(withTitle: "", action: #selector(toggleWake), keyEquivalent: "")
        wakeItem.target = self
        menu.addItem(withTitle: "Stop Everything (Esc Esc)", action: #selector(stopAll), keyEquivalent: "").target = self
        model.preview = UserDefaults.standard.bool(forKey: "preview")
        previewItem = menu.addItem(withTitle: "Preview Only", action: #selector(togglePreview), keyEquivalent: "")
        previewItem.target = self
        previewItem.state = model.preview ? .on : .off
        yoloItem = menu.addItem(withTitle: "YOLO Mode", action: #selector(toggleYolo), keyEquivalent: "")
        yoloItem.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",").target = self
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
        NSApp.mainMenu = editMenu()

        startEngine()
        registerHotKey()
        watchForWake()
        model.refreshPermissions()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.model.refreshPermissions()
                _ = self?.stopKey?.isReady   // starts listening once permission is granted
                self?.checkWakePause()
            }
        }
        // Only take the keyboard if there is something to type; the user may be typing elsewhere.
        if model.naming { show() } else if UserDefaults.standard.bool(forKey: "minimized"), model.settings.provider != nil { minimize() } else { panel.orderFrontRegardless() }
    }

    /// Never visible in a menu bar app, but without it ⌘V, ⌘C, ⌘A and ⌘W do nothing.
    private func editMenu() -> NSMenu {
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        edit.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        let main = NSMenu()
        main.addItem(withTitle: "Edit", action: nil, keyEquivalent: "").submenu = edit
        return main
    }

    private func startEngine() {
        do {
            let config = try Config.load()
            model.settings = config
            connectSettings()
            wakeOn = config.wakeWord; wakePhrases = config.wakePhrases
            setName(config.name)
            model.naming = config.assistantName == nil
            model.offeringWake = !config.wakeWord && !config.wakeAsked
            model.rename = { [weak self] in self?.rename($0) }
            let approver = PanelApprover(model: model)
            approver.show = { [weak self] in
                if let self, self.model.minimized { let aside = self.steppedAside; self.expand(); self.expandedToAsk = true; self.steppedAside = aside }
                self?.panel.orderFrontRegardless()
                if self?.model.conversing == true { self?.askAloud() }
            }
            model.answered = { [weak self] in
                guard let self else { return }
                if self.expandedToAsk { self.minimize() }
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
            tools.makeWay = { [weak self] p in await MainActor.run { self?.makeWay(p) } }
            tools.beforeInput = { [weak self] in await MainActor.run { self?.panel.releaseKeys() } }
            let stopKey = StopKey { [weak self] in DispatchQueue.main.async { self?.stopAll() } }
            self.stopKey = stopKey
            _ = stopKey.isReady
            tools.stopKeyReady = { stopKey.isReady }
            tools.previewOnly = model.preview
            tools.yolo = config.yoloActive()
            showYolo(tools.yolo)
            // Turned on in the file but never confirmed here, so ask now. Turned off in the file, so ask again next time.
            model.confirmingYolo = config.yoloMode && !tools.yolo
            if !config.yoloMode { Config.yoloConfirmed = false }
            model.setYolo = { [weak self] in self?.setYolo($0) }
            self.tools = tools
            try connect(config)
            model.choosingProvider = config.provider.map { [.anthropic, .gemini].contains($0) && !Keys.exists($0) } ?? true
            model.useKey = { [weak self] in self?.useKey($1, for: $0) }
            model.useClaudeCode = { [weak self] in self?.choose(.claudeCode) }
            model.useChatGPT = { [weak self] in self?.choose(.chatgpt) }
            model.removeKey = { [weak self] in self?.removeKey($0) }
            model.signIn = { [weak self] in self?.signIn(new: $0) }
            model.cancelSignIn = { [weak self] in self?.signInTask?.cancel() }
            model.signOut = { [weak self] in self?.signOut() }
            Task { @MainActor in
                model.chatGPT = await ChatGPTAccount.shared.status()
                if config.provider == .chatgpt, model.chatGPT?.signedIn != true { model.choosingProvider = true }
            }
            model.submit = { [weak self] text, spoken in
                guard let self else { return }
                if !spoken { self.model.conversing = false }
                self.leaveSettings()
                self.speaker.begin(enabled: spoken)
                self.model.add(.user, text)
                self.model.busy = true; self.model.note = nil
                self.panel.releaseKeys()
                if let tools = self.tools, let instant = Instant.parse(text, name: self.model.name,
                        app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier, last: self.lastInstant, isApp: Mac.hasApp(named:)) {
                    self.lastInstant = instant
                    self.runInstantly(instant, tools: tools)
                    return
                }
                self.lastInstant = nil
                let earlier = self.doneInstantly
                self.doneInstantly = []
                self.brain?.send(earlier.isEmpty ? text : "(Done earlier without you: \(earlier.joined(separator: "; ")).) \(text)")
            }
            model.stop = { [weak self] in self?.stopAll() }
            model.talk = { [weak self] in self?.talk() }
            listener.onText = { [weak self] in self?.model.draft = $0 }
            listener.whisper = whisper
            listener.onLevel = { [weak self] in self?.model.meter.show($0) }
            listener.onTranscribing = { [weak self] in
                guard let self else { return }
                self.model.transcribing = true
                self.status.button?.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "\(self.model.name) is transcribing")
            }
            listener.onFallback = { [weak self] why in self?.model.add(.error, "Whisper couldn't transcribe that, so Apple's recogniser is trying. \(why)") }
            whisper.onChange = { [weak self] in self?.showWhisper($0) }
            use(config)
            listener.onEnd = { [weak self] text, error in
                guard let self else { return }
                self.model.listening = false
                self.model.draft = ""
                self.showListening(false)
                if self.model.training != nil {
                    self.learn(text, error)
                } else if let id = self.approvalHeard {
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

    private func minimize() {
        expandedToAsk = false
        if !model.minimized { model.note = nil }
        model.minimized = true
        UserDefaults.standard.set(true, forKey: "minimized")
        // Where the panel's corner is, unless the pill was moved before.
        let moved = UserDefaults.standard.string(forKey: "pillCorner").map(NSPointFromString)
        panel.acceptsKeys = false
        panel.orderOut(nil)
        pill.fit(topRight: moved ?? NSPoint(x: panel.frame.maxX, y: panel.frame.maxY))
        pill.orderFrontRegardless()
    }

    private func expand() {
        expandedToAsk = false; steppedAside = false
        guard model.minimized else { return }
        model.minimized = false; model.note = nil
        UserDefaults.standard.set(false, forKey: "minimized")
        pill.orderOut(nil)
    }

    /// Uncovers a point that is about to be clicked.
    private func makeWay(_ p: CGPoint) {
        guard let top = NSScreen.screens.first?.frame.maxY else { return }
        let at = NSPoint(x: p.x, y: top - p.y)
        if let w = settingsWindow, w.isVisible, w.frame.contains(at) { w.close() }
        if panel.isVisible, panel.frame.contains(at) { minimize(); steppedAside = true }
        guard pill.isVisible, pill.frame.insetBy(dx: -6, dy: -6).contains(at) else { return }
        let floor = pill.screen?.visibleFrame.minY ?? 0
        pill.fit(topRight: NSPoint(x: pill.frame.maxX, y: at.y - 60 - pill.frame.height > floor ? at.y - 60 : at.y + 60 + pill.frame.height))
    }

    /// Shows whichever of the two is in use, without taking the keyboard.
    private func bringForward() { if model.minimized { pill.orderFrontRegardless() } else { panel.orderFrontRegardless() } }

    @objc func show() {
        expand()
        panel.acceptsKeys = true
        panel.makeKeyAndOrderFront(nil)
    }
    @objc func stopAll() {
        listener.cancel(); speaker.silence()
        model.listening = false; model.conversing = false; approvalHeard = nil; model.training = nil
        showListening(false)
        tools?.stopAll(); brain?.stop(); brain?.prepare()
    }

    /// Starts listening, or sends what was said so far. Talking over FluidAct interrupts it but keeps coding tasks going.
    @objc func talk() {
        if model.listening { listener.finish(); return }
        guard brain != nil, model.training == nil else { return }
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
        wake.stop()   // one microphone user at a time
        model.waiting = false; model.note = nil
        if model.training != nil { expand() }   // the steps are in the panel
        bringForward()
        model.draft = ""
        model.listening = true; model.transcribing = false
        showListening(true)
        if model.training == nil { brain?.warm() }
        listener.start(appleOnly: model.training != nil)
    }

    private func showListening(_ on: Bool) {
        status.button?.image = NSImage(systemSymbolName: on ? "mic.fill" : wake.isRunning ? "ear" : "sparkle",
                                       accessibilityDescription: on ? "\(model.name) is listening" : "FluidAct")
        if on { NSSound(named: "Tink")?.play() }
    }
    @objc func permissions() { Mac.requestPermissions() }

    // MARK: AI provider

    private func connect(_ config: Config) throws {
        guard let tools else { return }
        let new = try makePlanner(config, tools: tools) { [weak self] event in
            DispatchQueue.main.async { self?.handle(event) }
        }
        brain?.close()
        brain = new
        new.prepare()
        model.usingPlan = config.provider == .chatgpt
    }

    /// Whether these words are a whole instant command, so listening can end after a shorter pause.
    /// Typing is left out: people pause while dictating. Safe to call from any thread.
    private nonisolated func isWholeRequest(_ text: String) -> Bool {
        let (name, last) = instantContext.withLock { $0 }
        guard let instant = Instant.parse(text, name: name, app: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
                                          last: last, isApp: Mac.hasApp(named:)) else { return false }
        return !instant.steps.contains { $0.tool == "type_text" }
    }

    /// Simple requests, such as "scroll down", run at once with no model. Each step still goes through the safety checks.
    private func runInstantly(_ instant: Instant, tools: Tools) {
        let epoch = tools.currentEpoch
        Task { [weak self] in
            var failure: String?
            for step in instant.steps {
                let result = await tools.call(step.tool, step.json, epoch: epoch)
                if result.isError { failure = result.plainText.components(separatedBy: "\n\n").first; break }
            }
            await MainActor.run {
                guard let self else { return }
                if failure == nil { self.doneInstantly.append(instant.steps.map { Tools.describe($0.tool, $0.json) }.joined(separator: ", ")) }
                self.doneInstantly = Array(self.doneInstantly.suffix(10))
                self.handle(.finished(error: failure))
            }
        }
    }

    private func handle(_ event: BrainEvent) {
        switch event {
        case .text(let t):
            model.add(.assistant, t)
            speaker.stream(t)
        case .finished(let error):
            model.busy = false
            if steppedAside { expand(); panel.orderFrontRegardless() }
            // After an interruption we are already listening, so the conversation goes on.
            if error != nil, !model.listening { model.conversing = false }
            speaker.finish()
            if let error { model.add(.error, error) } else if let last = model.lines.last, last.kind == .assistant { model.showNote(last.text) }
        }
    }

    // MARK: Settings

    private func connectSettings() {
        model.hasKey = Keys.exists(.anthropic)
        model.hasGeminiKey = Keys.exists(.gemini)
        model.opensAtLogin = SMAppService.mainApp.status == .enabled
        model.openSettings = { [weak self] tab in if let tab { self?.model.settingsTab = tab }; self?.showSettings() }
        model.hide = { [weak self] in self?.panel.orderOut(nil) }
        model.change = { [weak self] in self?.change($0) }
        model.newChat = { [weak self] in
            guard let self, !self.model.busy else { return }
            self.brain?.update(self.model.settings)
            self.model.lines = []
            self.doneInstantly = []; self.lastInstant = nil
        }
        model.setPreview = { [weak self] in self?.setPreview($0) }
        model.setRecognizer = { [weak self] in self?.setRecognizer($0) }
        model.setWake = { [weak self] on in if on != self?.wakeOn { self?.toggleWake() } }
        model.showLog = { NSWorkspace.shared.activateFileViewerSelecting([Config.home.appendingPathComponent("audit.jsonl")]) }
        model.loadChatModels = { [weak self] in
            guard let model = self?.model else { return }
            if model.settings.provider == .gemini, model.geminiModels.isEmpty, let key = Keys.read(.gemini) {
                Task { @MainActor in model.geminiModels = ((try? await Gemini.models(key: key)) ?? []).map { ($0.id, $0.name) } }
            }
            guard model.settings.provider == .chatgpt, model.chatModels.isEmpty else { return }
            Task { @MainActor in model.chatModels = (try? await ChatGPTAccount.shared.models()) ?? [] }
        }
        model.setOpensAtLogin = { [weak self] on in
            do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
            catch { self?.model.settingsProblem = "macOS didn't allow that: \(error.localizedDescription)" }
            self?.model.opensAtLogin = SMAppService.mainApp.status == .enabled
            if on, SMAppService.mainApp.status == .requiresApproval { self?.model.settingsProblem = "Allow FluidAct in System Settings > General > Login Items." }
        }
        model.pickProjectFolder = { [weak self] in
            let p = NSOpenPanel()
            p.canChooseFiles = false; p.canChooseDirectories = true; p.prompt = "Add"
            guard let self, p.runModal() == .OK, let path = p.url?.path else { return }
            if let why = Config.problem(withProjectFolder: path) { self.model.settingsProblem = why; return }
            self.change { if !$0.projectRoots.map(Policy.resolve).contains(Policy.resolve(path)) { $0.projectRoots.append((path as NSString).abbreviatingWithTildeInPath) } }
        }
        model.pickBlockedApp = { [weak self] in
            let p = NSOpenPanel()
            p.allowedContentTypes = [.application]; p.directoryURL = URL(fileURLWithPath: "/Applications"); p.prompt = "Block"
            guard let self, p.runModal() == .OK, let url = p.url else { return }
            guard let id = Bundle(url: url)?.bundleIdentifier else { self.model.settingsProblem = "That app has no identifier, so it can't be blocked."; return }
            self.change { if !$0.blockedApps.contains(id) { $0.blockedApps.append(id) } }
        }
    }

    private func change(_ edit: (inout Config) -> Void) {
        guard !model.busy else { model.settingsProblem = "Wait for the current request to finish, then try again."; return }
        do {
            var config = try Config.load()   // keeps any edits made to the file since launch
            let before = config
            edit(&config)
            try config.save()
            model.settings = config
            model.settingsProblem = nil
            checkWakePause()
            // When to listen for the wake phrase matters to nothing else.
            var unchanged = config
            (unchanged.wakeAwayMinutes, unchanged.wakePausesForCalls, unchanged.wakePausesOnBattery) = (before.wakeAwayMinutes, before.wakePausesForCalls, before.wakePausesOnBattery)
            unchanged.yoloLevel = before.yoloLevel
            // The YOLO level changes only what asks, so the conversation goes on.
            guard (try? JSONEncoder().encode(unchanged)) != (try? JSONEncoder().encode(before)) else {
                if config.yoloLevel != before.yoloLevel { tools?.update(config) }
                return
            }
            tools?.update(config)
            brain?.update(config)            // its instructions mention some of these
            let note = "Settings changed, so this is a new conversation."
            if let last = model.lines.last, last.text != note { model.add(.activity, note) }
        } catch { model.settingsProblem = "Could not save the setting: \(error.localizedDescription)" }
    }

    @objc private func showSettings() {
        if settingsWindow == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 560), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "FluidAct Settings"
            w.isReleasedWhenClosed = false
            w.contentMinSize = NSSize(width: 640, height: 460)
            w.contentView = NSHostingView(rootView: SettingsView(model: model))
            w.center()
            settingsWindow = w
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.appBefore?.activate(); self?.appBefore = nil }
            }
        }
        model.settingsProblem = nil; model.providerProblem = nil
        if let front = NSWorkspace.shared.frontmostApplication, front.processIdentifier != getpid() { appBefore = front }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    /// A request is about the app the user was in, not about FluidAct's own settings, which the tools can't touch.
    private func leaveSettings() {
        if settingsWindow?.isVisible == true { settingsWindow?.close() }
    }

    /// Empty means the key that is already saved.
    private func useKey(_ typed: String, for provider: Provider) {
        let typed = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let key = typed.isEmpty ? Keys.read(provider) : typed else { model.providerProblem = "Enter your API key."; return }
        guard !model.checkingKey else { return }
        model.checkingKey = true; model.providerProblem = nil
        Task { @MainActor in
            defer { model.checkingKey = false }
            do {
                let why = provider == .gemini ? await Gemini.problem(withKey: key) : await ClaudeAPI.problem(withKey: key, model: try Config.load().model)
                if let why { model.providerProblem = why; return }
                if !typed.isEmpty { try Keys.save(key, for: provider) }
                if provider == .gemini { model.hasGeminiKey = true; model.geminiModels = [] } else { model.hasKey = true }
                choose(provider)
            } catch { model.providerProblem = error.localizedDescription }
        }
    }

    private func signIn(new: Bool) {
        guard !model.signingIn else { return }
        guard !model.busy else { model.providerProblem = "Wait for the current request to finish, then try again."; return }
        model.signingIn = true; model.providerProblem = nil
        signInTask = Task { @MainActor in
            do {
                let first = try await ChatGPTAccount.shared.signIn(new: new)
                model.signingIn = false
                choose(.chatgpt)
                model.planNotice = first
            } catch is CancellationError { model.signingIn = false } catch {
                model.signingIn = false
                model.providerProblem = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            }
            model.chatGPT = await ChatGPTAccount.shared.status()
            model.chatModels = []; model.loadChatModels()
            if settingsWindow?.isVisible == true { showSettings() } else { show() }
        }
    }

    private func signOut() {
        if model.usingPlan { stopAll() }
        Task { @MainActor in
            let told = await ChatGPTAccount.shared.signOut()
            model.chatGPT = await ChatGPTAccount.shared.status()
            model.providerProblem = told ? nil : "Signed out on this Mac, but OpenAI couldn't be told. You can also disconnect FluidAct in ChatGPT settings."
        }
    }

    private func choose(_ provider: Provider) {
        guard !model.busy else { model.providerProblem = "Wait for the current request to finish, then try again."; return }
        do {
            if provider == .claudeCode { _ = try Env.find("claude") }
            var config = try Config.load()
            config.provider = provider
            try config.save()
            model.settings = config
            try connect(config)
            model.choosingProvider = false; model.providerProblem = nil
            model.add(.activity, [
                .anthropic: "Connected to the Claude API with your key.", .gemini: "Connected to the Gemini API with your key.", .chatgpt: "Connected to ChatGPT.", .claudeCode: "Using Claude Code on this Mac.",
            ][provider]!)
        } catch { model.providerProblem = error.localizedDescription }
    }

    private func removeKey(_ provider: Provider) {
        Keys.remove(provider)
        if provider == .gemini { model.hasGeminiKey = false; model.geminiModels = [] } else { model.hasKey = false }
        model.providerProblem = "The saved key was removed from your keychain."
    }

    private func setName(_ name: String) {
        model.name = name; listener.name = name
        wakeItem.title = "Listen for “Hey \(name)”"
        wakeItem.state = wakeOn ? .on : .off
    }

    // MARK: Speech recognition

    private func setRecognizer(_ r: Recognizer) {
        do {
            var config = try Config.load()
            config.recognizer = r
            try config.save()
            model.settings = config
            announceWhisper = r == .whisper
            use(config)
        } catch { model.add(.error, "Could not save the setting: \(error.localizedDescription)") }
    }

    private func use(_ config: Config) {
        if config.recognizer == .whisper { whisper.start(model: config.whisperModel) } else { whisper.stop() }
    }

    private func showWhisper(_ state: Whisper.State) {
        model.whisperStatus = nil; model.whisperProgress = nil
        switch state {
        case .off: break
        case .downloading(let percent):
            model.whisperStatus = "Downloading the Whisper model “\(whisper.model)”: \(percent)%. Apple's recogniser is used until it's ready."
            model.whisperProgress = Double(percent) / 100
        case .loading: model.whisperStatus = "Preparing Whisper, which takes longer the first time. Apple's recogniser is used until it's ready."
        case .ready:
            if announceWhisper { model.add(.activity, "Whisper is ready.") }
            announceWhisper = false
        case .failed(let why):
            model.whisperStatus = "Whisper isn't available, so Apple's recogniser is used. Choose Apple and then Whisper in Settings to try again."
            model.add(.error, why)
        }
    }

    // MARK: Wake phrase

    private func watchForWake() {
        let name = model.name
        instantContext.withLock { $0.0 = name }
        wake.onPhrase = { [weak self] in self?.brain?.warm() }
        wake.isComplete = { [weak self] in self?.isWholeRequest($0) ?? false }
        listener.isComplete = { [weak self] in self?.isWholeRequest($0) ?? false }
        wake.onWake = { [weak self] rest in
            guard let self else { return }
            self.wake.stop()
            self.model.waiting = false
            guard self.canWait else { return }
            self.model.conversing = true
            self.bringForward()
            if rest.isEmpty { self.listen() } else { self.showListening(false); self.model.submit(rest, true) }
        }
        model.train = { [weak self] in self?.train() }
        model.declineWake = { [weak self] in
            guard let self else { return }
            // Giving up on teaching it again keeps what was learned before.
            if self.wakeOn { self.model.offeringWake = false; self.model.wakeProblem = nil } else { self.saveWake(on: false, phrases: []) }
        }
        model.cancelTraining = { [weak self] in
            guard let self else { return }
            self.listener.cancel()
            self.model.training = nil; self.model.listening = false; self.model.draft = ""
            if self.wakeOn { self.model.offeringWake = false }
            self.showListening(false)
        }
        wake.onError = { [weak self] in self?.wakeFailed($0) }
        // Never listen at the lock screen, where somebody else may be talking.
        let center = DistributedNotificationCenter.default()
        for (event, locked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            center.addObserver(forName: Notification.Name(event), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.screenLocked = locked
                    if locked { self?.listener.cancel(); self?.model.listening = false; self?.model.conversing = false }
                    self?.updateWake()
                }
            }
        }
        changes = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.updateWake()
            if self?.model.minimized == true { self?.pill.fit() }
        }
        updateWake()
    }

    /// Stops listening for the phrase while the user is away, another app records, or on battery, as set in Settings.
    private func checkWakePause() {
        let s = model.settings
        let now = wakeOn ? WakePause.reason(idle: Presence.idleSeconds, micUsers: s.wakePausesForCalls ? Presence.appsUsingMicrophone() : [],
                                            onBattery: s.wakePausesOnBattery && Presence.onBattery, config: s) : nil
        if now != model.wakePause { model.wakePause = now; updateWake() }
    }

    private var canWait: Bool {
        wakeOn && model.wakePause == nil && brain != nil && !screenLocked && !model.listening && !model.busy && !model.conversing && model.pending == nil && model.training == nil
    }

    /// Listens for the phrase only while nothing else is going on.
    private func updateWake() {
        guard canWait != wake.isRunning else { return }
        if canWait {
            do { try wake.start(name: model.name, learned: wakePhrases) } catch { wakeFailed(error.localizedDescription); return }
        } else { wake.stop() }
        model.waiting = wake.isRunning
        if !model.listening { showListening(false) }
    }

    private func wakeFailed(_ why: String) {
        wakeOn = false   // until relaunch or turned on again; the saved setting stays
        wakeItem.state = .off
        wake.stop()
        model.waiting = false
        model.add(.error, "Stopped listening for “Hey \(model.name)”: \(why)")
    }

    @objc private func toggleWake() {
        if wakeOn { saveWake(on: false, phrases: wakePhrases); return }
        if settingsWindow?.isVisible != true { show() }
        train()
    }

    private func train() {
        guard brain != nil else { return }
        model.offeringWake = true
        guard !model.busy, model.pending == nil else { model.wakeProblem = "Wait for the current request to finish, then try again."; return }
        listener.cancel()
        model.listening = false; model.conversing = false
        speaker.silence()
        model.wakeProblem = nil
        model.training = []
        listen()
    }

    /// Learns from three tries how this voice saying the name is heard, which is often not how it is spelled.
    private func learn(_ text: String, _ error: String?) {
        guard var heard = model.training else { return }
        if let error { model.training = nil; model.wakeProblem = error; return }
        heard.append(text.isEmpty ? [] : listener.guesses)
        if heard.count < 3 {
            model.training = heard
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                if self?.model.training?.count == heard.count, self?.model.listening == false { self?.listen() }
            }
            return
        }
        model.training = nil
        if let phrases = learnWake(heard, name: model.name) {
            saveWake(on: true, phrases: phrases)
            if wakeOn { model.add(.activity, "Ready. Say “Hey \(model.name)” any time. You can turn this off in Settings.") }
        } else {
            let list = heard.map { $0.first.map { "“\($0)”" } ?? "nothing" }.joined(separator: ", ")
            model.wakeProblem = "That wasn't clear enough. I heard \(list). Try again, or pick a longer name, such as Barnaby."
        }
    }

    private func saveWake(on: Bool, phrases: [String]) {
        do {
            var config = try Config.load()
            config.wakeWord = on; config.wakePhrases = phrases; config.wakeAsked = true
            try config.save()
            model.settings = config
            wakeOn = on; wakePhrases = phrases
            wakeItem.state = on ? .on : .off
            model.offeringWake = false; model.wakeProblem = nil
            updateWake()
        } catch { model.add(.error, "Could not save the setting: \(error.localizedDescription)") }
    }

    private func rename(_ name: String) {
        guard !model.busy else { model.settingsProblem = "Wait for the current request to finish, then try again."; return }
        do {
            var config = try Config.load()   // keeps any edits made to the file since launch
            config.assistantName = name
            instantContext.withLock { $0.0 = name }
            if name != model.name { config.wakeWord = false; config.wakePhrases = []; config.wakeAsked = false }
            try config.save()
            model.settings = config
            wakeOn = config.wakeWord; wakePhrases = config.wakePhrases
            wake.stop(); model.waiting = false
            setName(name)
            model.naming = false
            model.offeringWake = !config.wakeWord && !config.wakeAsked; model.wakeProblem = nil
            brain?.update(config)
            model.add(.activity, "You can call me \(name).")
        } catch { model.add(.error, "Could not save the name: \(error.localizedDescription)") }
    }

    @objc private func togglePreview() { setPreview(!model.preview) }

    private func setPreview(_ on: Bool) {
        model.preview = on
        tools?.previewOnly = on
        previewItem.state = on ? .on : .off
        UserDefaults.standard.set(on, forKey: "preview")
    }

    // MARK: YOLO mode

    @objc private func toggleYolo() {
        guard let tools else { return }
        if tools.yolo { setYolo(false) } else { model.confirmingYolo = true; show() }
    }

    private func setYolo(_ on: Bool) {
        // The tools can't click FluidAct anyway; this makes sure input they send can never confirm the card.
        guard let tools, !on || !StopKey.sent(NSApp.currentEvent?.cgEvent) else { return }
        model.confirmingYolo = false
        if !on { tools.yolo = false; Config.yoloConfirmed = false; showYolo(false) }   // off even if saving fails
        do {
            var config = try Config.load()
            config.yoloMode = on
            try config.save()
            model.settings = config
            if on { Config.yoloConfirmed = true; tools.yolo = true; showYolo(true) }
        } catch { model.add(.error, "Could not save the setting: \(error.localizedDescription)") }
    }

    private func showYolo(_ on: Bool) {
        model.yolo = on
        yoloItem.state = on ? .on : .off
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

    func applicationWillTerminate(_ n: Notification) { wake.stop(); listener.cancel(); tools?.stopAll(); brain?.close() }
}
