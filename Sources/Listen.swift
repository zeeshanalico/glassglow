// Listening: records the sound the Mac is playing, stops on silence, on the
// user's voice, or by hand, then turns the recording into a transcript for
// the chat input.

import AVFoundation
import CoreAudio
import Speech

struct ListenError: Error, CustomStringConvertible {
    let step: String
    let code: OSStatus
    var description: String { "\(step) failed (\(code))" }
}

func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Float {
    guard buffer.format.commonFormat == .pcmFormatFloat32 else { return 0 }
    var sum: Float = 0
    var count = 0
    let list = UnsafeMutableAudioBufferListPointer(buffer.mutableAudioBufferList)
    for part in list {
        guard let data = part.mData else { continue }
        let n = Int(part.mDataByteSize) / MemoryLayout<Float>.size
        let samples = data.bindMemory(to: Float.self, capacity: n)
        for i in 0..<n { sum += samples[i] * samples[i] }
        count += n
    }
    return count > 0 ? (sum / Float(count)).squareRoot() : 0
}

// MARK: - System audio

/// Captures everything the Mac plays, through a Core Audio tap.
final class SystemAudioTap {
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var deviceID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private(set) var format: AVAudioFormat?
    var isRunning: Bool { procID != nil }

    func start(on queue: DispatchQueue, handler: @escaping (AVAudioPCMBuffer) -> Void) throws {
        guard !isRunning else { return }
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.isPrivate = true
        description.muteBehavior = .unmuted

        var tap = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tap)
        guard status == noErr else { throw ListenError(step: "Creating the audio tap", code: status) }
        tapID = tap

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioTapPropertyFormat, mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &asbd)
        guard status == noErr, let format = AVAudioFormat(streamDescription: &asbd) else {
            stop()
            throw ListenError(step: "Reading the tap format", code: status)
        }
        self.format = format

        let outputUID: String
        do { outputUID = try Self.defaultOutputUID() } catch { stop(); throw error }
        let aggregate: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Glassglow Listener",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputUID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapDriftCompensationKey: true,
                kAudioSubTapUIDKey: description.uuid.uuidString,
            ]],
        ]
        status = AudioHardwareCreateAggregateDevice(aggregate as CFDictionary, &deviceID)
        guard status == noErr else { stop(); throw ListenError(step: "Creating the capture device", code: status) }

        status = AudioDeviceCreateIOProcIDWithBlock(&procID, deviceID, queue) { _, input, _, _, _ in
            guard let source = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: input, deallocator: nil),
                  source.frameLength > 0,
                  let copy = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: source.frameLength) else { return }
            copy.frameLength = source.frameLength
            let from = UnsafeMutableAudioBufferListPointer(source.mutableAudioBufferList)
            let to = UnsafeMutableAudioBufferListPointer(copy.mutableAudioBufferList)
            for i in 0..<min(from.count, to.count) {
                guard let src = from[i].mData, let dst = to[i].mData else { continue }
                memcpy(dst, src, Int(min(from[i].mDataByteSize, to[i].mDataByteSize)))
            }
            handler(copy)
        }
        guard status == noErr else { stop(); throw ListenError(step: "Attaching to the capture device", code: status) }
        status = AudioDeviceStart(deviceID, procID)
        guard status == noErr else { stop(); throw ListenError(step: "Starting capture", code: status) }
    }

    func stop() {
        if deviceID != kAudioObjectUnknown {
            if let procID = procID {
                AudioDeviceStop(deviceID, procID)
                AudioDeviceDestroyIOProcID(deviceID, procID)
            }
            AudioHardwareDestroyAggregateDevice(deviceID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        procID = nil
        deviceID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }

    private static func defaultOutputUID() throws -> String {
        var device = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        guard status == noErr else { throw ListenError(step: "Finding the output device", code: status) }

        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        address.mSelector = kAudioDevicePropertyDeviceUID
        status = AudioObjectGetPropertyData(device, &address, 0, nil, &size, &uid)
        guard status == noErr, let value = uid?.takeRetainedValue() else {
            throw ListenError(step: "Reading the output device", code: status)
        }
        return value as String
    }
}

// MARK: - Microphone

/// Watches the microphone level and reports when the user starts talking.
/// It keeps a running idea of the room's normal level (including whatever the
/// speakers leak into the mic) and fires only on something clearly louder.
final class MicMonitor {
    private let engine = AVAudioEngine()
    private var wanted = false
    private var running = false
    private var baseline: Float = 0
    private var loudBuffers = 0
    private var startedAt = Date()
    var onVoice: (() -> Void)?
    /// Called when the microphone can't be used, so the caller can say so.
    var onUnavailable: (() -> Void)?

    // Opening the microphone can take seconds (Bluetooth especially), so the
    // engine is started and stopped off the main thread. `wanted` belongs to
    // the main thread, `running` to `work`.
    private let work = DispatchQueue(label: "glass.mic")

    func start() {
        wanted = true
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                if !granted, self.wanted { self.onUnavailable?() }
                guard granted, self.wanted else { return }
                self.baseline = 0
                self.bleed = 0
                self.loudBuffers = 0
                self.startedAt = Date()
                self.work.async {
                    guard !self.running else { return }
                    let input = self.engine.inputNode
                    let format = input.outputFormat(forBus: 0)
                    guard format.sampleRate > 0, format.channelCount > 0 else {
                        return DispatchQueue.main.async { self.onUnavailable?() }
                    }
                    input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
                        let level = rmsLevel(buffer)
                        DispatchQueue.main.async { self.handle(level) }
                    }
                    do {
                        try self.engine.start()
                        self.running = true
                        DispatchQueue.main.async { self.startedAt = Date() }
                    } catch {
                        input.removeTap(onBus: 0)
                        DispatchQueue.main.async { self.onUnavailable?() }
                    }
                }
            }
        }
    }

    func stop() {
        wanted = false
        work.async {
            guard self.running else { return }
            self.engine.inputNode.removeTap(onBus: 0)
            self.engine.stop()
            self.running = false
        }
    }

    /// How loud the Mac itself is playing right now (set by the listener).
    var systemLevel: Float = 0
    /// How much of the Mac's own sound reaches the microphone, as a ratio.
    private var bleed: Float = 0

    private func handle(_ level: Float) {
        guard wanted else { return }
        let calibrating = Date().timeIntervalSince(startedAt) < 1.2
        // The speakers are picked up by the microphone too. Learn how strongly
        // (falling fast, rising slowly, so a voice does not teach it), and
        // only count sound well above what the speakers alone explain.
        let system = systemLevel
        if system > 0.004 {
            let ratio = min(level / system, 50)
            if bleed == 0 || calibrating { bleed = bleed == 0 ? ratio : bleed * 0.7 + ratio * 0.3 }
            else if ratio < bleed { bleed = bleed * 0.8 + ratio * 0.2 }
            else { bleed = bleed * 0.98 + ratio * 0.02 }
        }
        let threshold = max(0.03, baseline * 4, bleed * system * 3)
        if !calibrating && level > threshold {
            loudBuffers += 1
            if loudBuffers >= 6 { loudBuffers = 0; onVoice?() }
        } else {
            loudBuffers = 0
            baseline = baseline == 0 ? level : baseline * 0.95 + level * 0.05
        }
    }
}

// MARK: - Turning a recording into text

enum Recognizer {
    /// Speech to text with macOS's on-device transcriber. Nothing leaves the
    /// Mac, and it does not depend on Siri or Dictation being switched on.
    @discardableResult
    static func transcribe(_ url: URL, done: @escaping (String?, String?) -> Void) -> Task<Void, Never> {
        Task {
            var text: String?
            var problem: String?
            do {
                var locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
                if locale == nil {
                    locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
                }
                guard let locale = locale else { throw ListenError(step: "Finding a speech language", code: -1) }
                let transcriber = SpeechTranscriber(locale: locale, preset: .transcription)
                // The first use downloads the language model from Apple.
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await request.downloadAndInstall()
                }
                let analyzer = SpeechAnalyzer(modules: [transcriber])
                let file = try AVAudioFile(forReading: url)
                async let collected = transcriber.results.reduce(into: "") { $0 += String($1.text.characters) }
                if let last = try await analyzer.analyzeSequence(from: file) {
                    try await analyzer.finalizeAndFinish(through: last)
                } else {
                    await analyzer.cancelAndFinishNow()
                }
                let result = try await collected.trimmingCharacters(in: .whitespacesAndNewlines)
                if result.isEmpty { problem = "No speech was recognised" } else { text = result }
            } catch {
                problem = "Transcription failed: \(error.localizedDescription)"
            }
            let outcome = (text, problem)
            if Task.isCancelled { return }
            await MainActor.run { done(outcome.0, outcome.1) }
        }
    }
}

// MARK: - Live transcription

/// Turns audio into text while it is still arriving, so words can appear as
/// they are heard. `feed` and the stream state belong to `queue`; the text
/// belongs to the main thread.
final class LiveTranscriber {
    private let queue: DispatchQueue
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var converter: AVAudioConverter?
    private var target: AVAudioFormat?
    private var pending: [AVAudioPCMBuffer] = []
    private var pendingFrames = 0
    private var ready = false
    private var failed = false
    private var analyzer: SpeechAnalyzer?
    private var setupTask: Task<Void, Never>?
    private var resultsTask: Task<Void, Never>?
    private var finalText = ""
    private var volatileText = ""
    /// Everything heard so far, settled words followed by the current guess.
    var onText: ((String) -> Void)?

    init(queue: DispatchQueue) { self.queue = queue }

    func start(format: AVAudioFormat) {
        setupTask = Task {
            do {
                var locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale.current)
                if locale == nil {
                    locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US"))
                }
                guard let locale = locale else { throw ListenError(step: "Finding a speech language", code: -1) }
                let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
                if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                    try await request.downloadAndInstall()
                }
                guard let wanted = await SpeechAnalyzer.bestAvailableAudioFormat(
                    compatibleWith: [transcriber], considering: format) else {
                    throw ListenError(step: "Choosing an audio format", code: -2)
                }
                try Task.checkCancellation()
                let analyzer = SpeechAnalyzer(modules: [transcriber])
                let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
                try await analyzer.start(inputSequence: stream)
                // Cancelled while this was being set up: don't leave it running.
                if Task.isCancelled {
                    continuation.finish()
                    await analyzer.cancelAndFinishNow()
                    throw CancellationError()
                }
                self.analyzer = analyzer
                self.resultsTask = Task {
                    do {
                        for try await result in transcriber.results {
                            let piece = String(result.text.characters)
                            let settled = result.isFinal
                            await MainActor.run {
                                if settled { self.finalText += piece; self.volatileText = "" } else { self.volatileText = piece }
                                self.onText?(self.finalText + self.volatileText)
                            }
                        }
                    } catch { dlog("live results ended:", error) }
                }
                self.queue.async {
                    self.target = wanted
                    self.converter = AVAudioConverter(from: format, to: wanted)
                    self.continuation = continuation
                    self.ready = true
                    dlog("live ready, queued buffers:", self.pending.count)
                    for buffer in self.pending { self.send(buffer) }
                    self.pending = []; self.pendingFrames = 0
                }
            } catch {
                dlog("live transcription unavailable:", error)
                self.queue.async { self.failed = true; self.pending = []; self.pendingFrames = 0 }
            }
        }
    }

    /// Call on `queue` with each chunk of audio.
    func feed(_ buffer: AVAudioPCMBuffer) {
        if failed { return }
        if ready { send(buffer); return }
        // While the speech model is still getting ready (its first use can mean
        // a download) only the last minute is kept, not the whole recording.
        pending.append(buffer)
        pendingFrames += Int(buffer.frameLength)
        let limit = Int(buffer.format.sampleRate * 60)
        while pendingFrames > limit, pending.count > 1 {
            pendingFrames -= Int(pending.removeFirst().frameLength)
        }
    }

    private func send(_ buffer: AVAudioPCMBuffer) {
        guard let converter = converter, let target = target, let continuation = continuation else { return }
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
        if error == nil, out.frameLength > 0 { continuation.yield(AnalyzerInput(buffer: out)) }
    }

    /// Ends the audio and hands back the settled text (nil if live transcription never worked).
    func finish(done: @escaping (String?) -> Void) {
        Task {
            await setupTask?.value
            let broken: Bool = await withCheckedContinuation { c in
                queue.async { self.continuation?.finish(); c.resume(returning: self.failed) }
            }
            dlog("live finishing, broken:", broken)
            if broken { return await MainActor.run { done(nil) } }
            try? await analyzer?.finalizeAndFinishThroughEndOfInput()
            await resultsTask?.value
            await MainActor.run {
                let text = (self.finalText + self.volatileText).trimmingCharacters(in: .whitespacesAndNewlines)
                dlog("live final text:", text)
                done(text.isEmpty ? nil : text)
            }
        }
    }

    func cancel() {
        onText = nil
        setupTask?.cancel()
        queue.async { self.continuation?.finish(); self.failed = true }
        resultsTask?.cancel()
        let analyzer = self.analyzer
        Task { await analyzer?.cancelAndFinishNow() }
    }
}

// MARK: - The listener

final class Listener {
    enum State { case idle, armed, recording, processing }

    private(set) var state: State = .idle
    /// Start recording by itself whenever the Mac plays sound.
    var autoListen = false
    var stopOnVoice = true
    /// (text, isRecording) for the title-bar status line.
    var onStatus: ((String, Bool) -> Void)?
    /// The finished text, and whether it was already typed live as it was heard.
    var onResult: ((String, Bool) -> Void)?
    /// Text heard so far in the recording numbered by the second value.
    var onLive: ((String, Int) -> Void)?
    private var live: LiveTranscriber?
    private var feeding: LiveTranscriber? // the same object, as seen from `queue`
    private var liveSession = 0

    private let tap = SystemAudioTap()
    private let mic = MicMonitor()
    private let queue = DispatchQueue(label: "glass.listener")

    // Used only on `queue`.
    private var file: AVAudioFile?
    private var preroll: [AVAudioPCMBuffer] = []
    private var prerollFrames: AVAudioFrameCount = 0

    // Used only on the main thread.
    private var fileURL: URL?
    private var heardSound = false
    private var needQuietFirst = false
    private var loudSince: Date?
    private var quietSince: Date?
    private var recordStart = Date()
    private var lastTick = Date.distantPast

    private let loudLevel: Float = 0.004
    private let silenceSeconds: TimeInterval = 3
    private let maxSeconds: TimeInterval = 600
    private let noSoundSeconds: TimeInterval = 12

    /// True while the app's own page is making sound (ChatGPT reading aloud),
    /// which must not start an automatic recording of itself.
    var isOwnSoundPlaying: (() -> Bool)?
    private var micNote = ""
    private var starting = false
    private var startCalledOff = false
    /// The transcriber settling the end of a recording, so it can still be cancelled.
    private var finishing: LiveTranscriber?
    /// Automatic recording could not be switched on.
    var onAutoListenFailed: (() -> Void)?
    private var outputChange: DispatchWorkItem?
    private var transcription: Task<Void, Never>?
    private var processingID = 0
    private var processingFile: URL?
    private let transcribeLimit: TimeInterval = 180

    init() {
        mic.onVoice = { [weak self] in
            guard let self = self, self.state == .recording else { return }
            self.finish(reason: "you spoke")
        }
        mic.onUnavailable = { [weak self] in
            // Shown next to the timer, so the switch is not silently useless.
            self?.micNote = " · mic off, speaking won't stop it"
        }
        // Headphones plugged in, speakers chosen: the capture is tied to the
        // old device and has to be set up again for the new one.
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main) { [weak self] _, _ in
            guard let self = self else { return }
            self.outputChange?.cancel()
            let work = DispatchWorkItem { self.outputChanged() }
            self.outputChange = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
    }

    private func outputChanged() {
        guard tapOn else { return }
        dlog("output device changed, state:", state)
        if state == .recording { finish(reason: "output changed") }
        guard tapOn else { return } // a manual recording has just released it
        tapWork.async {
            self.tap.stop()
            var problem: Error?
            do {
                try self.tap.start(on: self.queue) { [weak self] buffer in self?.receive(buffer) }
            } catch { problem = error }
            DispatchQueue.main.async {
                self.lastBuffer = Date()
                guard let problem = problem else { return }
                self.tapOn = false
                if self.state == .armed { self.state = .idle }
                self.autoListen = false
                self.onAutoListenFailed?()
                self.onStatus?("Can't record the Mac's sound: \(problem)", false)
                self.clearStatus(after: 6)
            }
        }
    }

    /// Sets the capture up without holding the window; `done` runs on the main thread.
    private func startTapAsync(_ done: @escaping (Bool) -> Void) {
        if tapOn && tap.isRunning { return done(true) }
        tapWork.async {
            var problem: Error?
            do {
                try self.tap.start(on: self.queue) { [weak self] buffer in self?.receive(buffer) }
            } catch { problem = error }
            DispatchQueue.main.async {
                if let problem = problem {
                    self.onStatus?("Can't record the Mac's sound: \(problem)", false)
                    self.clearStatus(after: 6)
                    return done(false)
                }
                self.tapOn = true
                done(true)
            }
        }
    }

    // MARK: Controls

    /// Returns false when listening could not be switched on.
    @discardableResult
    func setAutoListen(_ on: Bool) -> Bool {
        autoListen = on
        defer { updateWatchdog() }
        if on, state == .idle {
            onStatus?("Starting…", false)
            startTapAsync { ok in
                guard ok else {
                    self.autoListen = false
                    self.onAutoListenFailed?()
                    return
                }
                // Switched back off, or a recording started, while this was setting up.
                guard self.autoListen else { if self.state == .idle { self.stopTap() }; return }
                guard self.state == .idle else { return }
                self.state = .armed
                self.needQuietFirst = false
                self.onStatus?("Waiting for sound…", false)
                self.updateWatchdog()
            }
        } else if !on, state == .armed {
            stopTap()
            state = .idle
            onStatus?("", false)
        }
        return true
    }

    // The audio callbacks drive the clock. If they stop arriving (the output
    // device changed, or capture is not allowed), this keeps time instead, so a
    // recording can never sit on "Recording" forever.
    private var watchdog: Timer?
    private var lastBuffer = Date()
    private func updateWatchdog() {
        let needed = state == .recording
        if needed, watchdog == nil {
            lastBuffer = Date()
            watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                guard let self = self, self.state == .recording else { return }
                if Date().timeIntervalSince(self.lastBuffer) > 1.5 { self.handle(0, fromTap: false) }
            }
        } else if !needed, let timer = watchdog {
            timer.invalidate()
            watchdog = nil
        }
    }

    /// The manual button: start now, or stop and send.
    func toggle() {
        switch state {
        case .idle, .armed:
            if tapOn && tap.isRunning { return beginRecording(heard: false) }
            // Setting up the tap takes a few seconds, and must not freeze the
            // window or claim to be recording before it is.
            // A second press while it is still starting calls the start off.
            if starting {
                startCalledOff = true
                onStatus?("", false)
                return
            }
            starting = true
            startCalledOff = false
            onStatus?("Starting…", false)
            let pressed = Date()
            startTapAsync { ok in
                self.starting = false
                dlog("tap ready after", Date().timeIntervalSince(pressed), "s")
                guard ok, !self.startCalledOff, self.state == .idle || self.state == .armed else { return }
                self.beginRecording(heard: false)
            }
        case .recording:
            finish(reason: "stopped")
        case .processing:
            cancel() // the button is the way out of a stuck transcription
        }
    }

    func cancel() {
        if state == .processing {
            transcription?.cancel()
            transcription = nil
            processingID += 1 // a result that still arrives is ignored
            finishing?.cancel() // also when it is stuck settling the last words
            finishing = nil
            dropLive()
            if let url = processingFile { try? FileManager.default.removeItem(at: url) }
            processingFile = nil
            return rest(message: "Transcription cancelled", quietFirst: true)
        }
        guard state == .recording else { return }
        defer { updateWatchdog() }
        dropLive()
        mic.stop()
        let url = fileURL
        queue.async {
            self.feeding = nil
            self.file = nil
            if let url = url { try? FileManager.default.removeItem(at: url) }
        }
        rest(message: "Recording discarded", quietFirst: true)
    }

    /// Stops live transcription and takes back whatever it had typed.
    private func dropLive() {
        live?.cancel()
        live = nil
        onLive?("", liveSession)
    }

    // MARK: Recording

    /// Every start and stop of the tap goes through this queue, in order.
    private let tapWork = DispatchQueue(label: "local.glasschat.tap", qos: .userInitiated)
    private var tapOn = false

    /// Tearing the tap down can take a moment; it must not hold up the window.
    private func stopTap() {
        tapOn = false
        tapWork.async { self.tap.stop() }
    }

    private func startTap() -> Bool {
        if tapOn && tap.isRunning { return true }
        do {
            // After any stop still in progress, so the two never overlap.
            try tapWork.sync { try tap.start(on: queue) { [weak self] buffer in self?.receive(buffer) } }
            tapOn = true
            return true
        } catch {
            onStatus?("Can't record the Mac's sound: \(error)", false)
            clearStatus(after: 6)
            return false
        }
    }

    /// Runs on `queue` for every chunk of system audio.
    private func receive(_ buffer: AVAudioPCMBuffer) {
        let level = rmsLevel(buffer)
        if let file = file {
            try? file.write(from: buffer)
            feeding?.feed(buffer)
        } else {
            preroll.append(buffer)
            prerollFrames += buffer.frameLength
            let limit = AVAudioFrameCount(buffer.format.sampleRate)
            while prerollFrames > limit, let first = preroll.first {
                prerollFrames -= first.frameLength
                preroll.removeFirst()
            }
        }
        DispatchQueue.main.async { self.handle(level) }
    }

    private func handle(_ level: Float, fromTap: Bool = true) {
        let now = Date()
        if fromTap { lastBuffer = now; mic.systemLevel = level }
        let loud = level > loudLevel
        switch state {
        case .armed:
            if needQuietFirst {
                if loud { quietSince = nil } else {
                    quietSince = quietSince ?? now
                    if now.timeIntervalSince(quietSince!) >= 1 { needQuietFirst = false; quietSince = nil }
                }
                return
            }
            if loud {
                loudSince = loudSince ?? now
                if now.timeIntervalSince(loudSince!) >= 0.25 {
                    if isOwnSoundPlaying?() == true { loudSince = nil; needQuietFirst = true; return }
                    beginRecording(heard: true)
                }
            } else {
                loudSince = nil
            }
        case .recording:
            if loud {
                heardSound = true
                quietSince = nil
            } else if heardSound {
                quietSince = quietSince ?? now
                if now.timeIntervalSince(quietSince!) >= silenceSeconds { return finish(reason: "sound stopped") }
            }
            let elapsed = now.timeIntervalSince(recordStart)
            if elapsed >= maxSeconds { return finish(reason: "time limit") }
            // Nothing audible at all: stop instead of showing "Recording" for minutes.
            if !heardSound, elapsed >= noSoundSeconds { return finish(reason: "no sound") }
            if now.timeIntervalSince(lastTick) >= 0.5 {
                lastTick = now
                onStatus?(String(format: "Recording %d:%02d", Int(elapsed) / 60, Int(elapsed) % 60) + micNote, true)
            }
        default:
            break
        }
    }

    private func beginRecording(heard: Bool) {
        guard let format = tap.format else { return }
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("glasschat-\(UUID().uuidString).caf")
        fileURL = url
        heardSound = heard
        loudSince = nil
        quietSince = nil
        recordStart = Date()
        state = .recording
        liveSession += 1
        let session = liveSession
        let live = LiveTranscriber(queue: queue)
        live.onText = { [weak self] text in
            guard let self = self, session == self.liveSession, self.state != .idle, self.state != .armed else { return }
            self.onLive?(text, session)
        }
        self.live = live
        live.start(format: format)
        queue.async {
            self.feeding = live
            if heard { for buffer in self.preroll { live.feed(buffer) } }
            self.file = try? AVAudioFile(
                forWriting: url, settings: format.settings,
                commonFormat: format.commonFormat, interleaved: format.isInterleaved)
            if heard { for buffer in self.preroll { try? self.file?.write(from: buffer) } }
            self.preroll = []
            self.prerollFrames = 0
            if self.file == nil {
                // Never claim to be recording with nowhere to write.
                DispatchQueue.main.async {
                    guard self.state == .recording, self.fileURL == url else { return }
                    self.mic.stop()
                    self.rest(message: "Couldn't create the recording file", quietFirst: true)
                }
            }
        }
        micNote = ""
        if stopOnVoice { mic.start() }
        onStatus?("Recording 0:00", true)
        updateWatchdog()
    }

    private func finish(reason: String) {
        guard state == .recording, let url = fileURL else { return }
        state = .processing
        mic.stop()
        updateWatchdog()
        // Nothing more to capture: don't keep tapping the Mac's sound while transcribing.
        if !autoListen { stopTap() }
        let length = Date().timeIntervalSince(recordStart)
        let heard = heardSound
        dlog("listen finish:", reason, "seconds:", length)
        queue.async {
            self.feeding = nil
            self.file = nil // closes the file
            DispatchQueue.main.async { self.process(url, length: length, heard: heard) }
        }
    }

    private func process(_ url: URL, length: TimeInterval, heard: Bool) {
        let cleanUp = { try? FileManager.default.removeItem(at: url) }
        // Cancelled in the moment between stopping and getting here.
        guard state == .processing else { _ = cleanUp(); return dropLive() }
        guard heard, length >= 1.5 else {
            _ = cleanUp()
            dropLive()
            return rest(
                message: heard ? "Too short to use" : "No sound heard. If something was playing, allow audio recording in System Settings",
                quietFirst: true)
        }
        onStatus?("Transcribing… (press record to cancel)", false)
        processingID += 1
        let id = processingID
        processingFile = url
        let done: (String?, String?) -> Void = { text, problem in
            guard id == self.processingID, self.state == .processing else { return }
            self.transcription = nil
            self.processingFile = nil
            _ = cleanUp()
            if let text = text { self.onResult?(text, false) }
            self.rest(message: text == nil ? (problem ?? "Nothing recognised") : "Transcribed", quietFirst: true)
        }
        if let live = live {
            // The words were transcribed as they arrived; just settle the ending.
            // If that never worked, the saved recording is transcribed instead.
            self.live = nil
            finishing = live
            live.finish { text in
                if self.finishing === live { self.finishing = nil }
                guard id == self.processingID, self.state == .processing else { return }
                if let text = text {
                    self.processingFile = nil
                    _ = cleanUp()
                    self.onResult?(text, true)
                    self.rest(message: "Transcribed", quietFirst: true)
                } else {
                    self.onLive?("", self.liveSession)
                    self.transcription = Recognizer.transcribe(url, done: done)
                }
            }
        } else {
            transcription = Recognizer.transcribe(url, done: done)
        }
        // A language-model download or the analysis itself can stall.
        DispatchQueue.main.asyncAfter(deadline: .now() + transcribeLimit) {
            guard id == self.processingID, self.state == .processing else { return }
            self.cancel()
            self.onStatus?("Transcription took too long and was stopped", false)
        }
    }

    /// Back to waiting (auto) or fully off (manual), leaving a short message.
    private func rest(message: String, quietFirst: Bool) {
        fileURL = nil
        if autoListen, startTap() {
            state = .armed
            needQuietFirst = quietFirst
            quietSince = nil
            loudSince = nil
        } else {
            stopTap()
            state = .idle
        }
        updateWatchdog()
        onStatus?(message, false)
        clearStatus(after: 4)
    }

    private var statusGeneration = 0
    private func clearStatus(after seconds: TimeInterval) {
        statusGeneration += 1
        let generation = statusGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            // A newer message has its own timer; don't wipe it early.
            guard generation == self.statusGeneration else { return }
            switch self.state {
            case .idle: self.onStatus?("", false)
            case .armed: self.onStatus?("Waiting for sound…", false)
            default: break
            }
        }
    }
}
