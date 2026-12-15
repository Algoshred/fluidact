import AppKit
import Carbon.HIToolbox
import Combine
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
    /// Routine actions run without asking.
    @Published var yolo = false
    /// Show the card that asks whether to turn that on.
    @Published var confirmingYolo = false
    var setYolo: (Bool) -> Void = { _ in }
    @Published var name = Config.defaultName
    @Published var naming = false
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
    private let whisper = Whisper()
    private var recognizerItems: [Recognizer: NSMenuItem] = [:]
    /// Whisper was just chosen, so say when it is ready.
    private var announceWhisper = false
    private let wake = WakeListener()
    private var wakeItem: NSMenuItem!
    private var yoloItem: NSMenuItem!
    private var wakeOn = false
    private var wakePhrases: [String] = []
    private var screenLocked = false
    private var changes: AnyCancellable?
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
        wakeItem = menu.addItem(withTitle: "", action: #selector(toggleWake), keyEquivalent: "")
        wakeItem.target = self
        let recognizers = NSMenu()
        for (r, title) in [(Recognizer.apple, "Apple"), (.whisper, "Whisper")] {
            let item = recognizers.addItem(withTitle: title, action: #selector(chooseRecognizer), keyEquivalent: "")
            item.target = self; item.representedObject = r
            recognizerItems[r] = item
        }
        menu.addItem(withTitle: "Speech Recognition", action: nil, keyEquivalent: "").submenu = recognizers
        menu.addItem(withTitle: "Stop Everything (Esc Esc)", action: #selector(stopAll), keyEquivalent: "").target = self
        model.preview = UserDefaults.standard.bool(forKey: "preview")
        let previewItem = menu.addItem(withTitle: "Preview Only", action: #selector(togglePreview), keyEquivalent: "")
        previewItem.target = self
        previewItem.state = model.preview ? .on : .off
        yoloItem = menu.addItem(withTitle: "YOLO Mode", action: #selector(toggleYolo), keyEquivalent: "")
        yoloItem.target = self
        menu.addItem(withTitle: "Change Name…", action: #selector(changeName), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Grant Permissions…", action: #selector(permissions), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu

        startEngine()
        registerHotKey()
        watchForWake()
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
            wakeOn = config.wakeWord; wakePhrases = config.wakePhrases
            setName(config.name)
            model.naming = config.assistantName == nil
            model.offeringWake = !config.wakeWord && !config.wakeAsked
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
            tools.yolo = config.yoloActive()
            showYolo(tools.yolo)
            // Turned on in the file but never confirmed here, so ask now. Turned off in the file, so ask again next time.
            model.confirmingYolo = config.yoloMode && !tools.yolo
            if !config.yoloMode { Config.yoloConfirmed = false }
            model.setYolo = { [weak self] in self?.setYolo($0) }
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
            listener.whisper = whisper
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

    @objc func show() {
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
        model.waiting = false
        panel.orderFrontRegardless()
        model.draft = ""
        model.listening = true; model.transcribing = false
        showListening(true)
        listener.start(appleOnly: model.training != nil)
    }

    private func showListening(_ on: Bool) {
        status.button?.image = NSImage(systemSymbolName: on ? "mic.fill" : wake.isRunning ? "ear" : "sparkle",
                                       accessibilityDescription: on ? "\(model.name) is listening" : "FluidAct")
        if on { NSSound(named: "Tink")?.play() }
    }
    @objc func permissions() { Mac.requestPermissions() }

    @objc private func changeName() { model.naming = true; show() }

    private func setName(_ name: String) {
        model.name = name; listener.name = name
        wakeItem.title = "Listen for “Hey \(name)”"
        wakeItem.state = wakeOn ? .on : .off
    }

    // MARK: Speech recognition

    @objc private func chooseRecognizer(_ item: NSMenuItem) {
        guard let r = item.representedObject as? Recognizer else { return }
        do {
            var config = try Config.load()
            config.recognizer = r
            try config.save()
            announceWhisper = r == .whisper
            use(config)
            panel.orderFrontRegardless()   // shows the download
        } catch { model.add(.error, "Could not save the setting: \(error.localizedDescription)") }
    }

    private func use(_ config: Config) {
        for (r, item) in recognizerItems { item.state = r == config.recognizer ? .on : .off }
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
            model.whisperStatus = "Whisper isn't available, so Apple's recogniser is used. Choose Whisper in the menu to try again."
            model.add(.error, why)
        }
    }

    // MARK: Wake phrase

    private func watchForWake() {
        wake.onWake = { [weak self] rest in
            guard let self else { return }
            self.wake.stop()
            self.model.waiting = false
            guard self.canWait else { return }
            self.model.conversing = true
            self.panel.orderFrontRegardless()
            if rest.isEmpty { self.listen() } else { self.showListening(false); self.model.submit(rest, true) }
        }
        model.train = { [weak self] in self?.train() }
        model.declineWake = { [weak self] in
            guard let self else { return }
            self.saveWake(on: false, phrases: [])
        }
        model.cancelTraining = { [weak self] in
            guard let self else { return }
            self.listener.cancel()
            self.model.training = nil; self.model.listening = false; self.model.draft = ""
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
        changes = model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.updateWake() }
        updateWake()
    }

    private var canWait: Bool {
        wakeOn && brain != nil && !screenLocked && !model.listening && !model.busy && !model.conversing && model.pending == nil && model.training == nil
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
        show()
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
            if wakeOn { model.add(.activity, "Ready. Say “Hey \(model.name)” any time. Turn this off from the menu bar icon.") }
        } else {
            let list = heard.map { $0.first.map { "“\($0)”" } ?? "nothing" }.joined(separator: ", ")
            model.wakeProblem = "That wasn't clear enough. I heard \(list). Try again, or pick a longer name such as \(Config.defaultName)."
        }
    }

    private func saveWake(on: Bool, phrases: [String]) {
        do {
            var config = try Config.load()
            config.wakeWord = on; config.wakePhrases = phrases; config.wakeAsked = true
            try config.save()
            wakeOn = on; wakePhrases = phrases
            wakeItem.state = on ? .on : .off
            model.offeringWake = false; model.wakeProblem = nil
            updateWake()
        } catch { model.add(.error, "Could not save the setting: \(error.localizedDescription)") }
    }

    private func rename(_ name: String) {
        guard !model.busy else { model.add(.error, "Wait for this request to finish, then change the name."); return }
        do {
            var config = try Config.load()   // keeps any edits made to the file since launch
            config.assistantName = name
            if name != model.name { config.wakeWord = false; config.wakePhrases = []; config.wakeAsked = false }
            try config.save()
            wakeOn = config.wakeWord; wakePhrases = config.wakePhrases
            wake.stop(); model.waiting = false
            setName(name)
            model.naming = false
            model.offeringWake = !config.wakeWord && !config.wakeAsked; model.wakeProblem = nil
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

    func applicationWillTerminate(_ n: Notification) { wake.stop(); listener.cancel(); tools?.stopAll(); brain?.stop(); server?.close() }
}
