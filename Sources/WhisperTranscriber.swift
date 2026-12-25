// Live Assist with Whisper: the same job as LiveTranscriber, done by a Whisper
// model running on this Mac (whisper.cpp, built by tools/build-whisper.sh).
//
// Whisper does not take sound as it arrives. The speech heard so far is decoded
// again and again while it grows, so the words firm up as the sentence goes on.

import AVFoundation

/// What Live Assist needs from a speech recogniser.
protocol SpeechStream: AnyObject {
    /// Everything heard so far in this stretch of speech.
    var onText: ((String) -> Void)? { get set }
    func start(format: AVAudioFormat)
    /// Call on the capture queue with each chunk of audio.
    func feed(_ buffer: AVAudioPCMBuffer)
    func cancel()
}

extension LiveTranscriber: SpeechStream {}

/// The Whisper model, loaded once and shared by every stretch of speech.
final class WhisperModel {
    static let shared = WhisperModel()
    static let fileName = "ggml-small-q5_1.bin"
    static let source = URL(string: "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-small-q5_1.bin")!
    static let expectedBytes: Int64 = 190_085_487

    static var folder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Glassglow/models", isDirectory: true)
    }
    static var file: URL { folder.appendingPathComponent(fileName) }
    static var isDownloaded: Bool {
        let size = (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.int64Value ?? 0
        return size == expectedBytes
    }

    /// Decoding runs here, one at a time.
    let work = DispatchQueue(label: "glass.whisper", qos: .userInitiated)
    private var context: OpaquePointer?
    private var language = strdup("en")

    /// Loads the model if it is not loaded yet. Call on `work`.
    func load() -> Bool {
        if context != nil { return true }
        guard WhisperModel.isDownloaded else { return false }
        whisper_log_set({ _, _, _ in }, nil) // it is chatty on stderr otherwise
        var params = whisper_context_default_params()
        params.use_gpu = true
        let started = Date()
        context = whisper_init_from_file_with_params(WhisperModel.file.path, params)
        // The first decode is slow while the graphics code is prepared; spend it now.
        if context != nil { _ = transcribe([Float](repeating: 0, count: 16000)) }
        dlog("whisper: model loaded:", context != nil, "in", String(format: "%.1f s", Date().timeIntervalSince(started)))
        if let code = Locale.current.language.languageCode?.identifier, whisper_lang_id(code) >= 0 {
            free(language)
            language = strdup(code)
        }
        return context != nil
    }

    /// Frees the model's memory when Live Assist stops.
    func unload() {
        work.async {
            if let context = self.context { whisper_free(context) }
            self.context = nil
        }
    }

    /// 16 kHz mono samples to text. Call on `work`.
    func transcribe(_ samples: [Float]) -> String? {
        guard let context = context else { return nil }
        var params = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
        params.n_threads = 4
        params.print_progress = false
        params.print_realtime = false
        params.print_timestamps = false
        params.print_special = false
        params.translate = false
        params.no_context = true
        params.no_timestamps = true
        params.single_segment = false
        params.suppress_blank = true
        params.suppress_nst = true
        params.temperature_inc = 0 // one pass: a retry would double the wait
        params.language = UnsafePointer(language)
        // Whisper works on 30 seconds whatever the length. Looking only as far
        // as the sound goes makes a short sentence several times faster.
        let seconds = Double(samples.count) / 16000
        params.audio_ctx = Int32(min(1500, max(384, Int(seconds * 50) + 96)))
        let status = samples.withUnsafeBufferPointer { whisper_full(context, params, $0.baseAddress, Int32($0.count)) }
        guard status == 0 else { return nil }
        var text = ""
        for i in 0..<whisper_full_n_segments(context) {
            if let piece = whisper_full_get_segment_text(context, i) { text += String(cString: piece) }
        }
        return WhisperModel.clean(text)
    }

    /// Whisper writes notes such as "[BLANK_AUDIO]" or "(music)" for sound that is not speech.
    static func clean(_ text: String) -> String {
        var out = ""
        var depth = 0
        for character in text {
            if character == "[" || character == "(" { depth += 1; continue }
            if character == "]" || character == ")" { depth = max(0, depth - 1); continue }
            if depth == 0 { out.append(character) }
        }
        return out.split(separator: " ").joined(separator: " ")
    }

    // MARK: Getting the model

    private var download: URLSessionDownloadTask?
    private var watcher: NSKeyValueObservation?

    /// Downloads the model once. `progress` gets 0...1, `done` an error message or nil. Both on the main thread.
    func fetch(progress: @escaping (Double) -> Void, done: @escaping (String?) -> Void) {
        if WhisperModel.isDownloaded { return done(nil) }
        guard download == nil else { return }
        let task = URLSession.shared.downloadTask(with: WhisperModel.source) { temp, response, error in
            var problem: String?
            if let temp = temp, (response as? HTTPURLResponse)?.statusCode == 200 {
                do {
                    try FileManager.default.createDirectory(at: WhisperModel.folder, withIntermediateDirectories: true)
                    try? FileManager.default.removeItem(at: WhisperModel.file)
                    try FileManager.default.moveItem(at: temp, to: WhisperModel.file)
                    if !WhisperModel.isDownloaded { problem = "The Whisper model arrived incomplete" }
                } catch { problem = "Couldn't save the Whisper model: \(error.localizedDescription)" }
            } else {
                problem = "Couldn't download the Whisper model: \(error?.localizedDescription ?? "the server refused")"
            }
            DispatchQueue.main.async {
                self.download = nil
                self.watcher = nil
                done(problem)
            }
        }
        watcher = task.progress.observe(\.fractionCompleted) { value, _ in
            let fraction = value.fractionCompleted
            DispatchQueue.main.async { progress(fraction) }
        }
        download = task
        task.resume()
    }
}

final class WhisperTranscriber: SpeechStream {
    var onText: ((String) -> Void)?
    private let queue: DispatchQueue
    private let model = WhisperModel.shared

    // Used only on the capture queue.
    private var converter: AVAudioConverter?
    private var target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!
    private var samples: [Float] = []
    private var quietLead: [Float] = [] // a little sound from before the first word
    private var speaking = false
    private var decoding = false
    private var cancelled = false
    private var lastLoud = 0 // index into `samples` just after the last audible chunk

    private let loudLevel: Float = 0.004
    private let maxSamples = 16000 * 28

    init(queue: DispatchQueue) { self.queue = queue }

    func start(format: AVAudioFormat) {
        converter = AVAudioConverter(from: format, to: target)
        model.work.async { _ = self.model.load() }
    }

    func cancel() {
        onText = nil
        queue.async { self.cancelled = true; self.samples = [] }
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        guard !cancelled, let converter = converter else { return }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return }
        var given = false
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if given { status.pointee = .noDataNow; return nil }
            given = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, out.frameLength > 0, let data = out.floatChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: data, count: Int(out.frameLength)))
        let loud = rmsLevel(out) > loudLevel
        if !speaking {
            // Silence is never given to Whisper: it invents words for it.
            guard loud else {
                quietLead.append(contentsOf: chunk)
                if quietLead.count > 4800 { quietLead.removeFirst(quietLead.count - 4800) }
                return
            }
            speaking = true
            samples = quietLead
            quietLead = []
        }
        samples.append(contentsOf: chunk)
        if loud { lastLoud = samples.count }
        if samples.count > maxSamples {
            let extra = samples.count - maxSamples
            samples.removeFirst(extra)
            lastLoud = max(0, lastLoud - extra)
        }
        decodeIfDue()
    }

    /// One decode at a time; the next starts as soon as there is more speech.
    private func decodeIfDue() {
        guard !decoding, !cancelled else { return }
        // Up to the last sound and a moment past it (the end of a word fades
        // out quietly), not the silence after.
        let end = min(samples.count, lastLoud + 4800)
        guard end >= 8000, end > decodedThrough else { return } // half a second is too little to go on
        // While the sentence is still coming, wait for a little more of it;
        // once it has gone quiet, settle the ending straight away.
        let quiet = samples.count - lastLoud
        if quiet < 4000, end - decodedThrough < 6400 { return }
        if quiet >= 4000, quiet < 4800 { return } // one decode of the whole ending, not two
        decoding = true
        decodedThrough = end
        let slice = Array(samples[0..<end])
        model.work.async {
            let started = Date()
            let text = self.model.load() ? self.model.transcribe(slice) : nil
            let took = Date().timeIntervalSince(started)
            self.queue.async {
                self.decoding = false
                guard !self.cancelled else { return }
                if let text = text {
                    dlog("whisper:", String(format: "%.1f s of sound in %.2f s:", Double(slice.count) / 16000, took), text)
                    DispatchQueue.main.async { self.onText?(text) }
                }
                self.decodeIfDue()
            }
        }
    }
    private var decodedThrough = 0
}
