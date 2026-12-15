import AVFoundation
import FluidActCore
import Speech

func makeRecognizer() throws -> SFSpeechRecognizer {
    guard let r = SFSpeechRecognizer() ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US")) else {
        throw FluidActError("Speech recognition is not available for your language")
    }
    // Never fall back to a server: audio stays on this Mac.
    guard r.supportsOnDeviceRecognition else {
        throw FluidActError("On-device speech recognition isn't installed for \(r.locale.identifier). Turn on Dictation in System Settings > Keyboard.")
    }
    return r
}

func configure(_ r: SFSpeechRecognitionRequest, name: String) {
    r.requiresOnDeviceRecognition = true
    r.shouldReportPartialResults = true
    r.addsPunctuation = true
    r.contextualStrings = [name, "Hey \(name)", "Codex", "Claude", "Claude Code"]
}

/// Listens for one request and ends it when the speaker pauses. Main thread only.
final class Listener {
    /// The assistant's name, which speech recognition is told to expect.
    var name = Config.defaultName
    var onText: (String) -> Void = { _ in }
    var onEnd: (_ text: String, _ error: String?) -> Void = { _, _ in }

    private var engine: AVAudioEngine?
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var recognizer: SFSpeechRecognizer?
    private var timer: Timer?
    private var text = ""
    /// The latest guesses at what was said, best first. Valid until the next `start`.
    private(set) var guesses: [String] = []
    private var lastChange = Date()
    private var finishing = false
    /// Changes whenever a session starts or ends, so late callbacks are ignored.
    private var session = 0

    func start() {
        cancel()
        guesses = []
        let mine = session
        SFSpeechRecognizer.requestAuthorization { speech in
            AVCaptureDevice.requestAccess(for: .audio) { mic in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.session == mine else { return }
                    guard speech == .authorized, mic else {
                        self.end("", "FluidAct needs Microphone and Speech Recognition access in System Settings > Privacy & Security.")
                        return
                    }
                    do { try self.begin(mine) } catch { self.end("", error.localizedDescription) }
                }
            }
        }
    }

    private func begin(_ mine: Int) throws {
        let recognizer = try makeRecognizer(), request = SFSpeechAudioBufferRecognitionRequest(), engine = AVAudioEngine()
        configure(request, name: name)
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw FluidActError("No microphone found") }
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in request.append(buffer) }
        self.recognizer = recognizer; self.request = request; self.engine = engine
        engine.prepare()
        try engine.start()
        lastChange = Date()
        task = recognizer.recognitionTask(with: request) { result, error in
            let heard = result?.bestTranscription.formattedString, all = result?.transcriptions.map(\.formattedString) ?? [], final = result?.isFinal ?? false
            let problem = error?.localizedDescription
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == mine else { return }
                if let heard, !heard.isEmpty { self.guesses = [heard] + all.filter { $0 != heard } }
                if let heard, !heard.isEmpty, heard != self.text {
                    self.text = heard; self.lastChange = Date(); self.onText(heard)
                }
                if final { self.end(self.text, nil) }
                // Ending with no words is reported as an error; that is just silence.
                else if let problem { self.end(self.text, self.text.isEmpty && !self.finishing ? problem : nil) }
            }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, !self.finishing else { return }
            let quiet = Date().timeIntervalSince(self.lastChange)
            if quiet > (self.text.isEmpty ? 8 : 1.4) { self.finish() }
        }
    }

    /// Stops recording and sends what was heard once recognition settles.
    func finish() {
        guard !finishing else { return }
        finishing = true
        guard request != nil else { end("", nil); return }
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        let mine = session
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.session == mine else { return }
            self.end(self.text, nil)
        }
    }

    /// Stops without sending anything.
    func cancel() {
        session += 1
        timer?.invalidate(); timer = nil
        if let engine, !finishing { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        task?.cancel()
        engine = nil; request = nil; task = nil; recognizer = nil
        text = ""; finishing = false
    }

    private func end(_ text: String, _ error: String?) {
        cancel()
        onEnd(text, error)
    }
}

/// Reads replies aloud, sentence by sentence, for requests that were spoken. Main thread only.
final class Speaker: NSObject, AVSpeechSynthesizerDelegate {
    /// Called once a spoken reply is complete and has been read out.
    var onDone: () -> Void = {}
    private let synth = AVSpeechSynthesizer()
    private var queued = Set<ObjectIdentifier>()
    private var replyComplete = false
    private var afterQuestion: (() -> Void)?
    private var enabled = false
    private var buffer = ""

    override init() { super.init(); synth.delegate = self }

    func begin(enabled: Bool) { silence(); self.enabled = enabled }
    func stream(_ text: String) {
        guard enabled else { return }
        buffer += text
        say(takeSentences(&buffer))
    }
    func finish() {
        guard enabled else { return }
        say(buffer)
        buffer = ""
        replyComplete = true
        checkDone()
    }
    func say(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard enabled, !t.isEmpty else { return }
        let u = AVSpeechUtterance(string: t)
        queued.insert(ObjectIdentifier(u))
        synth.speak(u)
    }
    /// Reads a question, then runs `then` once everything queued has been read out.
    func ask(_ question: String, then: @escaping () -> Void) {
        say(question)
        afterQuestion = then
        checkDone()
    }
    /// Stops talking now, but keeps reading later parts of this reply.
    func skip() {
        afterQuestion = nil
        queued.removeAll()
        synth.stopSpeaking(at: .immediate)
    }
    func silence() { enabled = false; replyComplete = false; buffer = ""; skip() }

    private func checkDone() {
        guard queued.isEmpty else { return }
        if let next = afterQuestion { afterQuestion = nil; next(); return }
        guard replyComplete else { return }
        replyComplete = false
        onDone()
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        DispatchQueue.main.async { if self.queued.remove(ObjectIdentifier(u)) != nil { self.checkDone() } }
    }
}

/// `FluidAct --transcribe <audio file>`: checks speech recognition without a microphone.
func transcribeFile(_ path: String) -> Never {
    SFSpeechRecognizer.requestAuthorization { status in
        DispatchQueue.main.async {
            guard status == .authorized else { print("Speech Recognition access is off"); exit(1) }
            do {
                let recognizer = try makeRecognizer()
                let request = SFSpeechURLRecognitionRequest(url: URL(fileURLWithPath: path))
                configure(request, name: try Config.load().name)
                recognizer.recognitionTask(with: request) { result, error in
                    _ = recognizer
                    if let result, result.isFinal { print(result.bestTranscription.formattedString); exit(0) }
                    if let error { print(error.localizedDescription); exit(1) }
                }
            } catch { print(error.localizedDescription); exit(1) }
        }
    }
    RunLoop.main.run()
    exit(1)
}
