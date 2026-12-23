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
            kAudioAggregateDeviceNameKey: "Glass Chat Listener",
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
            mSelector: kAudioHardwarePropertyDefaultSystemOutputDevice,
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

    func start() {
        wanted = true
        AVCaptureDevice.requestAccess(for: .audio) { granted in
            DispatchQueue.main.async {
                if !granted, self.wanted { self.onUnavailable?() }
                guard granted, self.wanted, !self.running else { return }
                let input = self.engine.inputNode
                let format = input.outputFormat(forBus: 0)
                guard format.sampleRate > 0, format.channelCount > 0 else { return }
                self.baseline = 0
                self.loudBuffers = 0
                self.startedAt = Date()
                input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
                    let level = rmsLevel(buffer)
                    DispatchQueue.main.async { self.handle(level) }
                }
                do { try self.engine.start(); self.running = true } catch {
                    input.removeTap(onBus: 0)
                    self.onUnavailable?()
                }
            }
        }
    }

    func stop() {
        wanted = false
        guard running else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        running = false
    }

    private func handle(_ level: Float) {
        guard running else { return }
        let calibrating = Date().timeIntervalSince(startedAt) < 1.2
        let threshold = max(0.03, baseline * 4)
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

// MARK: - The listener

final class Listener {
    enum State { case idle, armed, recording, processing }

    private(set) var state: State = .idle
    /// Start recording by itself whenever the Mac plays sound.
    var autoListen = false
    var stopOnVoice = true
    /// (text, isRecording) for the title-bar status line.
    var onStatus: ((String, Bool) -> Void)?
    var onResult: ((String) -> Void)?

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
    }

    // MARK: Controls

    /// Returns false when listening could not be switched on.
    @discardableResult
    func setAutoListen(_ on: Bool) -> Bool {
        autoListen = on
        defer { updateWatchdog() }
        if on, state == .idle {
            guard startTap() else { autoListen = false; return false }
            state = .armed
            needQuietFirst = false
            onStatus?("Waiting for sound…", false)
        } else if !on, state == .armed {
            tap.stop()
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
            guard startTap() else { return }
            beginRecording(heard: false)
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
            if let url = processingFile { try? FileManager.default.removeItem(at: url) }
            processingFile = nil
            return rest(message: "Transcription cancelled", quietFirst: true)
        }
        guard state == .recording else { return }
        defer { updateWatchdog() }
        mic.stop()
        let url = fileURL
        queue.async {
            self.file = nil
            if let url = url { try? FileManager.default.removeItem(at: url) }
        }
        rest(message: "Recording discarded", quietFirst: true)
    }

    // MARK: Recording

    private func startTap() -> Bool {
        if tap.isRunning { return true }
        do {
            try tap.start(on: queue) { [weak self] buffer in self?.receive(buffer) }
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
        if fromTap { lastBuffer = now }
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
        queue.async {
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
        if !autoListen { tap.stop() }
        let length = Date().timeIntervalSince(recordStart)
        let heard = heardSound
        dlog("listen finish:", reason, "seconds:", length)
        queue.async {
            self.file = nil // closes the file
            DispatchQueue.main.async { self.process(url, length: length, heard: heard) }
        }
    }

    private func process(_ url: URL, length: TimeInterval, heard: Bool) {
        let cleanUp = { try? FileManager.default.removeItem(at: url) }
        guard heard, length >= 1.5 else {
            _ = cleanUp()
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
            if let text = text { self.onResult?(text) }
            self.rest(message: text == nil ? (problem ?? "Nothing recognised") : "Transcribed", quietFirst: true)
        }
        transcription = Recognizer.transcribe(url, done: done)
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
            tap.stop()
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
