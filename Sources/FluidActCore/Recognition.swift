import Foundation

/// What turns spoken requests into text. The wake phrase always uses Apple's.
public enum Recognizer: String, Codable { case apple, whisper }

/// Decides from loudness alone when somebody has finished speaking, for recognisers that only work on a finished recording.
/// Time is counted in audio, not on the clock.
public struct PauseDetector {
    public enum Outcome: Equatable { case listening, finished, silence }
    /// Somebody spoke, rather than a click or the sound that marks the start of listening.
    public private(set) var heard = false
    private var gate = SpeechGate()
    private var loud = 0.0, total = 0.0
    private let pause = 1.4, patience = 8.0, longest = 120.0

    public init() {}

    /// False if nothing was loud enough to be worth transcribing.
    public var mayHaveSpeech: Bool { heard || loud > 0 }

    public mutating func feed(level: Float, seconds: Double) -> Outcome {
        // The gate's own events are ignored: it also ends a stretch after 15 seconds, which would cut off a long request.
        _ = gate.feed(level: level, seconds: seconds, patience: pause)
        total += seconds
        if gate.quiet == 0 { loud += seconds } else if gate.quiet > pause, !heard { loud = 0 }
        if loud > 0.2 { heard = true }
        if total > longest { return heard ? .finished : .silence }
        if heard { return gate.quiet > pause ? .finished : .listening }
        // Someone who starts just before the end is not cut off.
        return total > patience && gate.quiet > 0.5 ? .silence : .listening
    }
}

/// Seconds to wait for a finished recording to be transcribed before giving up on it.
public func transcriptionLimit(audioSeconds: Double) -> Double { 10 + audioSeconds }

/// Tidies what Whisper wrote. It describes sounds that aren't speech, such as "[BLANK_AUDIO]" or "(wind blowing)"; those alone are silence.
public func cleanTranscript(_ text: String) -> String {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let notes = #"^((\[[^\]]*\]|\([^)]*\)|\*[^*]*\*|♪[^♪]*♪?)[\s.]*)+$"#
    return t.range(of: notes, options: .regularExpression) == nil ? t : ""
}

/// Where a Whisper model is kept, and whether all of it is there.
public struct WhisperStore {
    public static var base: URL { Config.home.appendingPathComponent("whisper") }
    public let model: String

    /// The name becomes part of a search pattern and a file name, so only plain names are accepted.
    public init(model: String) throws {
        guard model.range(of: "^[A-Za-z0-9][A-Za-z0-9._-]*$", options: .regularExpression) != nil else {
            throw FluidActError("“\(model)” is not a Whisper model name. Set whisperModel to a name such as small in ~/.fluidact/config.json.")
        }
        self.model = model
    }

    /// Written only once a model has been downloaded and loaded, so half a download is never mistaken for a whole one.
    private var record: URL { WhisperStore.base.appendingPathComponent("\(model).ready") }

    /// The model's folder, if it can be used without the internet.
    public func folder() -> URL? {
        guard let text = try? String(contentsOf: record, encoding: .utf8) else { return nil }
        let paths = text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
        guard paths.count == 2 else { return nil }
        func has(_ folder: URL, _ names: [String]) -> Bool {
            names.contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
        }
        let parts = ["MelSpectrogram", "AudioEncoder", "TextDecoder"]
        guard parts.allSatisfy({ has(paths[0], ["\($0).mlmodelc", "\($0).mlpackage"]) }),
              ["tokenizer.json", "tokenizer_config.json"].allSatisfy({ has(paths[1], [$0]) }) else { return nil }
        return paths[0]
    }

    public func markReady(folder: URL, tokenizer: URL) throws {
        try Data("\(folder.path)\n\(tokenizer.path)\n".utf8).write(to: record)
    }
}
