// Live Assist: what you say yourself. The microphone is transcribed on this
// Mac (with macOS's own recogniser, which costs almost no memory) so the
// assistant can be told what you already answered. Your words never trigger
// an answer; they only travel along with the next question.

import AVFoundation

final class MicStream {
    /// A finished stretch of your speech. Main thread.
    var onUtterance: ((String) -> Void)?
    /// The microphone could not be used. Main thread.
    var onUnavailable: (() -> Void)?

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "glass.assist.mic")
    private var feeding: LiveTranscriber? // on `queue`
    private var format: AVAudioFormat?    // on `queue`
    private var fileFeed: DispatchSourceTimer?

    // Main thread.
    private var transcriber: LiveTranscriber?
    private var wanted = false
    private var engineOn = false
    private var text = ""
    private var lastChange = Date()
    private var segment = 0
    private var timer: Timer?
    private let pause: TimeInterval = 1.5

    /// `file` (development only) stands in for the microphone.
    func start(file: URL? = nil) {
        guard !wanted else { return }
        wanted = true
        if let file = file { return startFile(file) }
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                guard self.wanted else { return }
                guard granted else { self.wanted = false; self.onUnavailable?(); return }
                let input = self.engine.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { self.wanted = false; self.onUnavailable?(); return }
                input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
                    guard let self = self else { return }
                    self.queue.async { self.feeding?.feed(buffer) }
                }
                do {
                    try self.engine.start()
                    self.engineOn = true
                    self.listen(format)
                } catch {
                    input.removeTap(onBus: 0)
                    self.wanted = false
                    self.onUnavailable?()
                }
            }
        }
    }

    func stop() {
        guard wanted else { return }
        wanted = false
        timer?.invalidate(); timer = nil
        fileFeed?.cancel(); fileFeed = nil
        transcriber?.cancel(); transcriber = nil
        queue.async { self.feeding = nil }
        if engineOn {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
            engineOn = false
        }
        text = ""
    }

    private func startFile(_ url: URL) {
        guard let feed = FileFeed(url, on: queue, handler: { [weak self] buffer in self?.feeding?.feed(buffer) }) else {
            wanted = false
            return
        }
        fileFeed = feed.timer
        listen(feed.format)
        feed.timer.resume()
    }

    private func listen(_ format: AVAudioFormat) {
        queue.sync { self.format = format }
        newSegment()
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func newSegment() {
        transcriber?.cancel()
        text = ""
        lastChange = Date()
        segment += 1
        let mine = segment
        let next = LiveTranscriber(queue: queue)
        next.onText = { [weak self] heard in
            guard let self = self, self.wanted, mine == self.segment else { return }
            let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
            if QuestionGate.normalised(trimmed) != QuestionGate.normalised(self.text) { self.lastChange = Date() }
            self.text = trimmed
        }
        transcriber = next
        queue.sync {
            self.feeding = next
            if let format = self.format { next.start(format: format) }
        }
    }

    private func tick() {
        guard wanted, !text.isEmpty, Date().timeIntervalSince(lastChange) >= pause else { return }
        let said = text
        newSegment()
        // A cough or a click can come back as a lone full stop.
        if !QuestionGate.words(said).isEmpty { onUtterance?(said) }
    }
}

/// Plays a sound file as if it were arriving live (development only): a tenth
/// of a second at a time, then silence, like a call that has gone quiet.
struct FileFeed {
    let timer: DispatchSourceTimer
    let format: AVAudioFormat

    init?(_ url: URL, on queue: DispatchQueue, handler: @escaping (AVAudioPCMBuffer) -> Void) {
        guard let file = try? AVAudioFile(forReading: url) else { return nil }
        let format = file.processingFormat
        let chunk = AVAudioFrameCount(format.sampleRate / 10)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.1)
        timer.setEventHandler {
            guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunk) else { return }
            try? file.read(into: buffer, frameCount: chunk)
            if buffer.frameLength < chunk {
                let from = Int(buffer.frameLength)
                buffer.frameLength = chunk
                for part in UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList) {
                    guard let data = part.mData else { continue }
                    let bytes = Int(format.streamDescription.pointee.mBytesPerFrame)
                    memset(data + from * bytes, 0, (Int(chunk) - from) * bytes)
                }
            }
            handler(buffer)
        }
        self.timer = timer
        self.format = format
    }
}
