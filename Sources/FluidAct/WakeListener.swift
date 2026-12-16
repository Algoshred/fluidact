import AVFoundation
import FluidActCore
import Speech

/// Waits for "Hey <name>". Audio is held in memory for about a second and recognised on this Mac only.
/// `start` and `stop` are for the main thread; everything else runs on `queue`.
final class WakeListener {
    /// Heard the phrase. The text is whatever came after it, possibly nothing. Called once, then listening stops.
    var onWake: (String) -> Void = { _ in }
    var onError: (String) -> Void = { _ in }
    /// Heard the phrase while the person is still talking, so a request is likely. Called on the main thread.
    var onPhrase: () -> Void = {}
    /// Whether the words after the phrase are already a whole request, such as "scroll down", so a shorter pause ends it.
    /// Called on the listener's queue, only when those words change.
    var isComplete: (String) -> Bool = { _ in false }
    private var checked: (text: String, complete: Bool) = ("", false)
    /// Everything recognised, for `--wake-test` only.
    var onHeard: ((String, Error?) -> Void)?

    private final class Segment {
        let request = SFSpeechAudioBufferRecognitionRequest()
        var task: SFSpeechRecognitionTask?
        var done = false
        /// The latest guesses, best first.
        var guesses: [String] = []
        /// An earlier guess contained the phrase.
        var heardPhrase = false
    }

    private let queue = DispatchQueue(label: "fluidact.wake")
    private var engine: AVAudioEngine?
    private var observer: NSObjectProtocol?

    private var recognizer: SFSpeechRecognizer?
    private var name = "", learned: [String] = []
    private var gate = SpeechGate()
    private var recent: [(buffer: AVAudioPCMBuffer, seconds: Double)] = []
    private var segment: Segment?
    private var active = false
    /// Seconds until recognition may start again after giving up in the middle of speech, on a cough for example.
    private var pause = 0.0

    var isRunning: Bool { engine != nil }

    func start(name: String, learned: [String]) throws {
        stop()
        let engine = AVAudioEngine()
        let format = engine.inputNode.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw FluidActError("No microphone found") }
        try prepare(name: name, learned: learned)
        engine.inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] b, _ in
            guard let self, let copy = WakeListener.copy(b) else { return }
            self.queue.async { self.process(copy) }
        }
        engine.prepare()
        do { try engine.start() } catch { stop(); throw error }
        self.engine = engine
        // Happens when headphones connect or the microphone changes.
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self else { return }
            do { try self.start(name: name, learned: learned) } catch { self.onError(error.localizedDescription) }
        }
    }

    /// Everything but the microphone, so tests can supply audio themselves.
    func prepare(name: String, learned: [String]) throws {
        let r = try makeRecognizer()
        queue.sync {
            recognizer = r; self.name = name; self.learned = learned
            gate = SpeechGate(); recent = []; active = true
        }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let engine { engine.inputNode.removeTap(onBus: 0); engine.stop() }
        engine = nil
        queue.sync { deactivate() }
    }

    private func deactivate() {
        active = false
        segment?.done = true
        segment?.task?.cancel()
        segment = nil; recognizer = nil; recent = []
    }

    static func copy(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let source = b.floatChannelData, let c = AVAudioPCMBuffer(pcmFormat: b.format, frameCapacity: b.frameLength),
              let target = c.floatChannelData else { return nil }
        c.frameLength = b.frameLength
        let planes = b.format.isInterleaved ? 1 : Int(b.format.channelCount)
        let count = Int(b.frameLength) * (b.format.isInterleaved ? Int(b.format.channelCount) : 1)
        for p in 0..<planes { target[p].update(from: source[p], count: count) }
        return c
    }

    func feed(_ b: AVAudioPCMBuffer) { queue.async { self.process(b) } }

    private func process(_ b: AVAudioPCMBuffer) {
        guard active, b.frameLength > 0, let data = b.floatChannelData?[0] else { return }
        let seconds = Double(b.frameLength) / b.format.sampleRate
        var sum: Float = 0
        for i in 0..<Int(b.frameLength) { sum += data[i] * data[i] }
        let level = (sum / Float(b.frameLength)).squareRoot()

        // After the phrase, allow a natural pause before taking the request as finished.
        let after = segment.flatMap(remainder)
        if let after, after != checked.text { checked = (after, isComplete(after)) }
        let patience = after.map { $0.isEmpty ? 0.9 : checked.complete ? 0.5 : 1.4 } ?? 0.8
        switch gate.feed(level: level, seconds: seconds, patience: patience) {
        case .began:
            begin()
            recent.forEach { segment?.request.append($0.buffer) }
        case .ended:
            segment?.request.append(b)
            if let s = segment { end(s) }
        case .none:
            pause -= seconds
            if gate.speaking, segment == nil, pause <= 0 {
                begin()
                recent.forEach { segment?.request.append($0.buffer) }
            }
        }
        segment?.request.append(b)
        // Keep the last moment, so the first sound of "Hey" isn't lost.
        recent.append((b, seconds))
        while recent.reduce(0, { $0 + $1.seconds }) > 1 { recent.removeFirst() }
    }

    private func match(_ s: Segment) -> String? {
        s.guesses.lazy.compactMap { wakeRemainder($0, name: self.name, learned: self.learned) }.first
    }

    /// What followed the phrase. If only an earlier guess had the phrase, its request may be cut short,
    /// so this is empty and the user is asked to say it again.
    private func remainder(_ s: Segment) -> String? { match(s) ?? (s.heardPhrase ? "" : nil) }

    private func begin() {
        guard let recognizer else { return }
        let s = Segment()
        configure(s.request, name: name)
        s.task = recognizer.recognitionTask(with: s.request) { [weak self, weak s] result, error in
            let guesses = result?.transcriptions.map(\.formattedString) ?? [], final = result?.isFinal ?? false
            self?.queue.async {
                guard let self, let s, !s.done else { return }
                if guesses.contains(where: { !$0.isEmpty }) {
                    s.guesses = guesses
                    if self.match(s) != nil {
                        if !s.heardPhrase { DispatchQueue.main.async { self.onPhrase() } }
                        s.heardPhrase = true
                    }
                }
                self.onHeard?(guesses.joined(separator: " | "), error)
                if final || error != nil { self.finish(s) }
            }
        }
        segment = s
    }

    private func end(_ s: Segment) {
        s.request.endAudio()
        segment = nil
        queue.asyncAfter(deadline: .now() + 1) { self.finish(s) }   // holds `s` until recognition settles
    }

    private func finish(_ s: Segment) {
        guard !s.done else { return }
        s.done = true
        s.task?.cancel()
        if segment === s { segment = nil; pause = 0.5 }
        guard active, let rest = remainder(s) else { return }
        deactivate()
        DispatchQueue.main.async { self.onWake(rest) }
    }
}

/// `FluidAct --wake-test <audio file> [name [learned phrase...]]`: runs a recording through the wake phrase listener, without a microphone.
func testWake(_ path: String, name: String?, learned: [String]) -> Never {
    SFSpeechRecognizer.requestAuthorization { status in
        guard status == .authorized else { print("Speech Recognition access is off"); exit(1) }
        do {
            let config = try Config.load(), wake = WakeListener()
            wake.onHeard = { t, e in print("  heard “\(t)”", e.map { "error: \($0.localizedDescription)" } ?? "") }
            wake.onWake = { print("woke, then heard: “\($0)”"); exit(0) }
            try wake.prepare(name: name ?? config.name, learned: name == nil ? config.wakePhrases : learned)
            let file = try AVAudioFile(forReading: URL(fileURLWithPath: path)), rate = file.processingFormat.sampleRate
            func send(_ b: AVAudioPCMBuffer) { wake.feed(b); usleep(UInt32(Double(b.frameLength) / rate * 1_000_000)) }
            while file.framePosition < file.length, let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) {
                try file.read(into: b)
                send(b)
            }
            for _ in 0..<Int(4 * rate / 1024) {
                guard let b = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: 1024) else { break }
                b.frameLength = 1024   // new buffers are silent
                send(b)
            }
            print("did not wake")
            exit(0)
        } catch { print(error.localizedDescription); exit(1) }
    }
    RunLoop.main.run()
    exit(1)
}
