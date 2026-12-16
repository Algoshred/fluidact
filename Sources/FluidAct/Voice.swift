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

/// Listens for one request and ends it when the speaker pauses. Apple's recogniser follows along; Whisper gets
/// the recording at the end, and Apple's takes over if that fails. Main thread only.
final class Listener {
    /// The assistant's name, which speech recognition is told to expect.
    var name = Config.defaultName
    /// Used instead of Apple's recogniser whenever it is ready.
    var whisper: Whisper?
    var onText: (String) -> Void = { _ in }
    /// Whether what was heard is already a whole request, such as "scroll down", so a shorter pause ends it.
    var isComplete: (String) -> Bool = { _ in false }
    private var complete = false
    var onEnd: (_ text: String, _ error: String?) -> Void = { _, _ in }
    /// Whisper has started on the recording. The microphone is off by now.
    var onTranscribing: () -> Void = {}
    /// Whisper failed, for the reason given, and Apple's recogniser is working on the same recording.
    var onFallback: (String) -> Void = { _ in }

    /// How loudly somebody is speaking, from 0 to 1.
    var onLevel: (Double) -> Void = { _ in }
    private var meter = LoudnessMeter()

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
    /// Set while recording for Whisper.
    private var pauses: PauseDetector?
    /// The request so far, kept in memory until it has been transcribed.
    private var recording: [AVAudioPCMBuffer] = []
    private var transcription: Task<String, Error>?
    private var fellBack = false
    /// Changes whenever a session starts or ends, so late callbacks are ignored.
    private var session = 0

    /// `appleOnly` is for learning the wake phrase, which has to be heard the way the wake phrase listener will hear it.
    func start(appleOnly: Bool = false) {
        cancel()
        guesses = []; complete = false
        let mine = session
        SFSpeechRecognizer.requestAuthorization { speech in
            AVCaptureDevice.requestAccess(for: .audio) { mic in
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.session == mine else { return }
                    let useWhisper = !appleOnly && self.whisper?.state == .ready
                    guard speech == .authorized || useWhisper, mic else {
                        self.end("", "FluidAct needs Microphone and Speech Recognition access in System Settings > Privacy & Security.")
                        return
                    }
                    do { if useWhisper { try self.record(mine) } else { try self.begin(mine) } } catch { self.end("", error.localizedDescription) }
                }
            }
        }
    }

    private func begin(_ mine: Int) throws {
        let recognizer = try makeRecognizer(), request = SFSpeechAudioBufferRecognitionRequest(), engine = AVAudioEngine()
        configure(request, name: name)
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw FluidActError("No microphone found") }
        engine.inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
            let level = Listener.loudness(buffer), seconds = Double(buffer.frameLength) / buffer.format.sampleRate
            DispatchQueue.main.async { [weak self] in
                if let self, self.session == mine { self.show(level, seconds) }
            }
        }
        self.recognizer = recognizer; self.request = request; self.engine = engine
        engine.prepare()
        try engine.start()
        lastChange = Date()
        recognise(request, with: recognizer, mine)
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
            guard let self, !self.finishing else { return }
            let quiet = Date().timeIntervalSince(self.lastChange)
            if quiet > (self.text.isEmpty ? 8 : self.complete ? 0.6 : 1.4) { self.finish() }
        }
    }

    private func recognise(_ request: SFSpeechRecognitionRequest, with recognizer: SFSpeechRecognizer, _ mine: Int) {
        task = recognizer.recognitionTask(with: request) { result, error in
            let heard = result?.bestTranscription.formattedString, all = result?.transcriptions.map(\.formattedString) ?? [], final = result?.isFinal ?? false
            let problem = error?.localizedDescription
            DispatchQueue.main.async { [weak self] in
                guard let self, self.session == mine else { return }
                if let heard, !heard.isEmpty { self.guesses = [heard] + all.filter { $0 != heard } }
                if let heard, !heard.isEmpty, heard != self.text {
                    self.text = heard; self.lastChange = Date(); self.onText(heard)
                    self.complete = self.isComplete(heard)
                }
                if final { self.end(self.text, nil) }
                // Ending with no words is reported as an error; that is just silence.
                else if let problem { self.end(self.text, self.text.isEmpty && (!self.finishing || self.fellBack) ? problem : nil) }
            }
        }
    }

    // MARK: Whisper

    /// Records until the speaker pauses, going by loudness because there are no words yet.
    private func record(_ mine: Int) throws {
        let engine = AVAudioEngine(), format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw FluidActError("No microphone found") }
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
            guard let copy = WakeListener.copy(buffer) else { return }
            let level = Listener.loudness(copy)
            DispatchQueue.main.async { [weak self] in
                if let self, self.session == mine { self.hear(copy, level: level) }
            }
        }
        self.engine = engine; pauses = PauseDetector()
        engine.prepare()
        try engine.start()
        lastChange = Date()
        // If the microphone is unplugged the sound stops coming, so send what there is.
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            if let self, Date().timeIntervalSince(self.lastChange) > 3 { self.finish() }
        }
    }

    /// The level of the loudest channel.
    private static func loudness(_ b: AVAudioPCMBuffer) -> Float {
        guard let data = b.floatChannelData, b.frameLength > 0 else { return 0 }
        return (0..<(b.format.isInterleaved ? 1 : Int(b.format.channelCount))).map { c in
            var sum: Float = 0
            for i in 0..<Int(b.frameLength) { sum += data[c][i] * data[c][i] }
            return (sum / Float(b.frameLength)).squareRoot()
        }.max() ?? 0
    }

    private func show(_ level: Float, _ seconds: Double) { if !finishing { onLevel(meter.feed(level: level, seconds: seconds)) } }

    private func hear(_ b: AVAudioPCMBuffer, level: Float) {
        show(level, Double(b.frameLength) / b.format.sampleRate)
        recording.append(b)
        lastChange = Date()
        guard !finishing else { return }
        switch pauses?.feed(level: level, seconds: Double(b.frameLength) / b.format.sampleRate) {
        case .finished?: finish()
        case .silence?: end("", nil)
        case .listening?, nil: break
        }
    }

    /// The language Apple's recogniser uses, so switching recogniser doesn't change it.
    static var language: String? { (SFSpeechRecognizer()?.locale ?? Locale(identifier: "en-US")).language.languageCode?.identifier }

    private var timeLimit: Double {
        transcriptionLimit(audioSeconds: recording.reduce(0) { $0 + Double($1.frameLength) / $1.format.sampleRate })
    }

    private func transcribe(_ mine: Int) {
        guard pauses?.mayHaveSpeech == true else { end("", nil); return }
        onTranscribing()
        guard let job = whisper?.transcribe(recording, language: Listener.language) else { fallBack("It isn't ready.", mine); return }
        transcription = job
        Task { @MainActor [weak self] in
            let result = await job.result
            guard let self, self.session == mine, self.transcription == job else { return }
            self.transcription = nil
            switch result {
            case .success(let heard):
                if !heard.isEmpty { self.guesses = [heard] }
                self.end(heard, nil)
            case .failure(let error): self.fallBack(error is CancellationError ? "It was turned off." : error.localizedDescription, mine)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + timeLimit) { [weak self] in
            guard let self, self.session == mine, self.transcription == job else { return }
            self.transcription = nil
            job.cancel()
            self.fallBack("It took too long.", mine)
        }
    }

    /// Gives the same recording to Apple's recogniser.
    private func fallBack(_ why: String, _ mine: Int) {
        onFallback(why)
        do {
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                throw FluidActError("Apple's recogniser needs Speech Recognition access in System Settings > Privacy & Security.")
            }
            let recognizer = try makeRecognizer(), request = SFSpeechAudioBufferRecognitionRequest()
            configure(request, name: name)
            self.recognizer = recognizer; self.request = request; fellBack = true
            recognise(request, with: recognizer, mine)
            recording.forEach(request.append)
            request.endAudio()
            DispatchQueue.main.asyncAfter(deadline: .now() + timeLimit) { [weak self] in
                guard let self, self.session == mine else { return }
                self.end(self.text, self.text.isEmpty ? "Apple's recogniser took too long." : nil)
            }
        } catch { end("", error.localizedDescription) }
    }

    // MARK: Ending

    /// Stops recording and sends what was heard once recognition settles.
    func finish() {
        guard !finishing else { return }
        finishing = true
        onLevel(0)
        guard request != nil || pauses != nil else { end("", nil); return }
        engine?.stop()
        engine?.inputNode.removeTap(onBus: 0)
        let mine = session
        if pauses != nil {
            // The last of the sound may still be on its way here, so let it join the recording first.
            DispatchQueue.main.async { [weak self] in if let self, self.session == mine { self.transcribe(mine) } }
            return
        }
        request?.endAudio()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, self.session == mine else { return }
            self.end(self.text, nil)
        }
    }

    /// Stops without sending anything.
    func cancel() {
        session += 1
        meter = LoudnessMeter(); onLevel(0)
        timer?.invalidate(); timer = nil
        if let engine, !finishing { engine.stop(); engine.inputNode.removeTap(onBus: 0) }
        task?.cancel(); transcription?.cancel()
        engine = nil; request = nil; task = nil; recognizer = nil
        pauses = nil; recording = []; transcription = nil
        text = ""; finishing = false; fellBack = false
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

private func transcribeFile(_ path: String, whisperModel: String) -> Never {
    let whisper = Whisper()
    whisper.onChange = { [unowned whisper] state in
        switch state {
        case .off: break
        case .downloading(let percent): print("Downloading the model: \(percent)%")
        case .loading: print("Preparing the model")
        case .failed(let why): print(why); exit(1)
        case .ready:
            do {
                let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
                guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)) else { throw FluidActError("The file is empty") }
                try file.read(into: b)
                guard let job = whisper.transcribe([b], language: Listener.language) else { throw FluidActError("Whisper isn't ready") }
                Task {
                    switch await job.result {
                    case .success(let text): print(text); exit(0)
                    case .failure(let error): print(error.localizedDescription); exit(1)
                    }
                }
            } catch { print(error.localizedDescription); exit(1) }
        }
    }
    whisper.start(model: whisperModel)
    withExtendedLifetime(whisper) { RunLoop.main.run() }
    exit(1)
}

/// `FluidAct --transcribe <audio file>`: checks the chosen recogniser without a microphone.
func transcribeFile(_ path: String) -> Never {
    if let config = try? Config.load(), config.recognizer == .whisper { transcribeFile(path, whisperModel: config.whisperModel) }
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
