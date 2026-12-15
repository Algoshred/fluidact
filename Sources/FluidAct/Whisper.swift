import AVFoundation
import FluidActCore
import WhisperKit

/// Recognises finished recordings with a Whisper model on this Mac. The internet is used only to fetch the model.
/// Main thread only; downloading, loading and transcribing happen off it.
final class Whisper {
    enum State: Equatable { case off, downloading(Int), loading, ready, failed(String) }
    var onChange: (State) -> Void = { _ in }
    private(set) var state = State.off { didSet { if state != oldValue { onChange(state) } } }
    private(set) var model = ""

    /// Loaded once, then used for every request.
    private var kit: WhisperKit?
    private var setup: Task<Void, Never>?
    private var latest: Task<String, Error>?
    /// Changes whenever a model is started or stopped, so late callbacks are ignored.
    private var attempt = 0

    /// Gets the model ready, downloading it if it isn't on this Mac. Does nothing if that is done or under way.
    func start(model: String) {
        if model == self.model {
            switch state {
            case .downloading, .loading, .ready: return
            case .off, .failed: break
            }
        }
        stop()
        self.model = model
        let mine = attempt, earlier = setup
        let store: WhisperStore
        do { store = try WhisperStore(model: model) } catch { state = .failed(error.localizedDescription); return }
        let saved = store.folder()
        state = saved == nil ? .downloading(0) : .loading
        func report(_ change: @escaping (Whisper) -> Void) {
            DispatchQueue.main.async { [weak self] in if let self, self.attempt == mine { change(self) } }
        }
        setup = Task.detached {
            await earlier?.value   // two downloads must not write to the same files
            guard !Task.isCancelled else { return }
            do {
                let kit = try await Whisper.load(store, saved: saved) { state in report { $0.state = state } }
                report { $0.kit = kit; $0.state = .ready }
            } catch { report { $0.state = .failed(error.localizedDescription) } }
        }
    }

    /// Frees the model, or stops fetching it. A download carries on from where it was next time.
    func stop() {
        attempt += 1
        setup?.cancel(); latest?.cancel()
        kit = nil
        state = .off
    }

    private static func load(_ store: WhisperStore, saved: URL?, report: @escaping (State) -> Void) async throws -> WhisperKit {
        var folder = saved
        if folder == nil {
            do {
                folder = try await WhisperKit.download(variant: store.model, downloadBase: WhisperStore.base) {
                    report(.downloading(Int($0.fractionCompleted * 100)))
                }
            } catch { throw FluidActError("The Whisper model “\(store.model)” could not be downloaded: \(error.localizedDescription)") }
            report(.loading)
        }
        guard let folder else { throw FluidActError("The Whisper model is missing") }
        do {
            // Logging stays off: it would put what was said in the system log.
            let kit = try await WhisperKit(WhisperKitConfig(downloadBase: WhisperStore.base, modelFolder: folder.path,
                                                            verbose: false, logLevel: .none, load: true, download: false))
            if saved == nil {
                // WhisperKit fetches the tokenizer itself, unless the model came with one.
                let fetched = HubApiWrapper(downloadBase: WhisperStore.base)
                    .localRepoLocation(HubApiWrapper.Repo(id: "openai/whisper-\(kit.modelVariant.description)"))
                let isFetched = FileManager.default.fileExists(atPath: fetched.appendingPathComponent("tokenizer.json").path)
                try store.markReady(folder: folder, tokenizer: isFetched ? fetched : folder)
            }
            return kit
        } catch {
            throw FluidActError("The Whisper model “\(store.model)” could not be loaded: \(error.localizedDescription) "
                + "If this keeps happening, delete \(WhisperStore.base.path) to download it again.")
        }
    }

    /// Transcribes a recording in `language`, or in whichever language it hears if Whisper doesn't know that one. Nil if Whisper isn't ready.
    func transcribe(_ recording: [AVAudioPCMBuffer], language: String?) -> Task<String, Error>? {
        guard let kit else { return nil }
        let earlier = latest
        let task = Task.detached(priority: .userInitiated) {
            _ = await earlier?.result   // one at a time; an earlier one has been cancelled by now
            try Task.checkCancellation()
            let samples = try Whisper.samples(recording)
            let known = language.flatMap { Constants.languageCodes.contains($0) ? $0 : nil }
            let options = DecodingOptions(language: known, detectLanguage: known == nil, skipSpecialTokens: true)
            let results: [TranscriptionResult] = try await kit.transcribe(audioArray: samples, decodeOptions: options)
            try Task.checkCancellation()
            return cleanTranscript(results.map(\.text).joined(separator: " "))
        }
        latest = task
        return task
    }

    /// Joins a recording into one channel at the rate Whisper expects.
    private static func samples(_ recording: [AVAudioPCMBuffer]) throws -> [Float] {
        let frames = recording.reduce(0) { $0 + $1.frameLength }
        guard let rate = recording.first?.format.sampleRate, let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1),
              let whole = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames), let out = whole.floatChannelData?[0] else {
            throw FluidActError("The recording could not be read")
        }
        var at = 0
        for b in recording {
            guard let data = b.floatChannelData else { continue }
            let channels = Int(b.format.channelCount)
            for i in 0..<Int(b.frameLength) {
                var sum: Float = 0
                for c in 0..<channels { sum += b.format.isInterleaved ? data[0][i * channels + c] : data[c][i] }
                out[at] = sum / Float(channels)
                at += 1
            }
        }
        whole.frameLength = AVAudioFrameCount(at)
        guard let ready = AudioProcessor.resampleAudio(fromBuffer: whole, toSampleRate: Double(WhisperKit.sampleRate), channelCount: 1) else {
            throw FluidActError("The recording could not be converted")
        }
        return AudioProcessor.convertBufferToArray(buffer: ready)
    }
}
