// Live Assist: listens to the sound the Mac is playing (the other person on a
// call), turns it into text on this Mac, and when they finish a question puts
// it to the assistant in the page, from the account you are signed in to.
//
// Only the Mac's own sound is heard, never the microphone, so everything in the
// transcript is the other person.

import AVFoundation
import Cocoa
import WebKit

final class LiveAssist {
    private(set) var running = false
    /// Send finished questions without waiting for the shortcut.
    var auto = false
    /// A line for the status pill; the second value is true while words are arriving.
    var onStatus: ((String, Bool) -> Void)?
    /// A question to put to the assistant.
    var onAsk: ((String) -> Void)?
    /// Listening stopped by itself (the Mac's sound could not be captured).
    var onStopped: ((String) -> Void)?
    /// True while the app's own page is making sound, which is not the other person.
    var isOwnSoundPlaying: (() -> Bool)?

    private let tap = SystemAudioTap()
    private let queue = DispatchQueue(label: "glass.assist")
    private let tapWork = DispatchQueue(label: "glass.assist.tap", qos: .userInitiated)

    // Used only on `queue`.
    private var feeding: SpeechStream?
    private var format: AVAudioFormat?

    // Used only on the main thread.
    private var transcriber: SpeechStream?
    /// Transcribe with the Whisper model in place of macOS's own recogniser.
    var useWhisper = false
    private var segment = 0
    private var text = ""
    private var lastChange = Date()
    private var lastSound = Date.distantPast
    private var heardAnySound = false
    private var startedAt = Date()
    private var timer: Timer?
    /// Statements heard lately: sent along with the next question as its background.
    private var background: [(text: String, at: Date)] = []
    /// A finished question waiting for the shortcut.
    private var held: (full: String, question: String)?
    private var lastAsked = ""
    private var lastAskedAt = Date.distantPast
    private var fileFeed: DispatchSourceTimer?
    /// What you said since the last question went out (see MicStream).
    private var spoken: [(text: String, at: Date)] = []
    /// Everything heard this session, for Copy Transcript. Kept until the next start.
    private(set) var log: [(at: Date, who: String, text: String)] = []
    private var outputChange: DispatchWorkItem?
    private var session = 0

    private let backgroundLife: TimeInterval = 60
    private let cooldown: TimeInterval = 3
    private let loudLevel: Float = 0.004

    init() {
        // Headphones plugged in or speakers chosen: capture has to be set up again.
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main) { [weak self] _, _ in
            guard let self = self, self.running, self.fileFeed == nil else { return }
            self.outputChange?.cancel()
            let work = DispatchWorkItem { self.restartTap() }
            self.outputChange = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
        }
    }

    // MARK: Starting and stopping

    /// `file` (development only) plays a recording into the transcriber in
    /// place of the Mac's sound.
    func start(file: URL? = nil) {
        guard !running else { return }
        running = true
        session += 1
        let mine = session
        text = ""; held = nil; background = []; spoken = []; log = []
        heardAnySound = false
        startedAt = Date()
        onStatus?("Starting…", false)
        let ready: (AVAudioFormat?, String?) -> Void = { format, problem in
            guard self.running, mine == self.session else { return }
            guard let format = format else {
                self.stop()
                self.onStopped?(problem ?? "Can't hear the Mac's sound")
                return
            }
            self.queue.sync { self.format = format }
            self.newSegment()
            self.onStatus?(self.idleLine, false)
            let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        // Whisper takes a few seconds to load; nothing is listened to before it is ready.
        if useWhisper {
            onStatus?("Loading the Whisper model…", false)
            let model = WhisperModel.shared
            model.work.async {
                let loaded = model.load()
                DispatchQueue.main.async {
                    guard self.running, mine == self.session else { return }
                    if !loaded { self.useWhisper = false }
                    self.begin(file, ready)
                }
            }
            return
        }
        begin(file, ready)
    }

    private func begin(_ file: URL?, _ ready: @escaping (AVAudioFormat?, String?) -> Void) {
        startedAt = Date()
        if let file = file { return startFile(file, ready) }
        tapWork.async {
            var problem: String?
            do {
                try self.tap.start(on: self.queue) { [weak self] buffer in self?.receive(buffer) }
            } catch { problem = "Can't hear the Mac's sound: \(error)" }
            let format = self.tap.format
            DispatchQueue.main.async { ready(problem == nil ? format : nil, problem) }
        }
    }

    func stop() {
        guard running else { return }
        running = false
        session += 1
        timer?.invalidate(); timer = nil
        fileFeed?.cancel(); fileFeed = nil
        transcriber?.cancel(); transcriber = nil
        queue.async { self.feeding = nil }
        tapWork.async { self.tap.stop() }
        if useWhisper { WhisperModel.shared.unload() }
        text = ""; held = nil; background = []; spoken = []
        onStatus?("", false)
    }

    private func restartTap() {
        guard running else { return }
        dlog("assist: output device changed")
        let mine = session
        tapWork.async {
            self.tap.stop()
            var problem: String?
            do {
                try self.tap.start(on: self.queue) { [weak self] buffer in self?.receive(buffer) }
            } catch { problem = "Can't hear the Mac's sound: \(error)" }
            let format = self.tap.format
            DispatchQueue.main.async {
                guard self.running, mine == self.session else { return }
                guard problem == nil, let format = format else {
                    self.stop()
                    self.onStopped?(problem ?? "Can't hear the Mac's sound")
                    return
                }
                self.queue.sync { self.format = format }
                self.newSegment()
            }
        }
    }

    private func startFile(_ url: URL, _ ready: @escaping (AVAudioFormat?, String?) -> Void) {
        guard let feed = FileFeed(url, on: queue, handler: { [weak self] buffer in self?.receive(buffer) }) else {
            return ready(nil, "Can't read \(url.lastPathComponent)")
        }
        fileFeed = feed.timer
        ready(feed.format, nil)
        feed.timer.resume()
    }

    // MARK: Hearing

    /// Runs on `queue` for every chunk of sound.
    private func receive(_ buffer: AVAudioPCMBuffer) {
        feeding?.feed(buffer)
        if rmsLevel(buffer) > loudLevel {
            DispatchQueue.main.async {
                if !self.heardAnySound { dlog("assist: first sound heard") }
                self.lastSound = Date(); self.heardAnySound = true
            }
        }
    }

    /// Starts transcribing afresh, so each stretch of speech is judged alone.
    private func newSegment() {
        transcriber?.cancel()
        text = ""
        lastChange = Date()
        segment += 1
        let mine = segment
        let next: SpeechStream = useWhisper ? WhisperTranscriber(queue: queue) : LiveTranscriber(queue: queue)
        next.onText = { [weak self] heard in
            guard let self = self, self.running, mine == self.segment else { return }
            let trimmed = heard.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed != self.text else { return }
            // Punctuation settling a moment after the words is not more speech.
            if QuestionGate.normalised(trimmed) != QuestionGate.normalised(self.text) { self.lastChange = Date() }
            self.text = trimmed
            if !trimmed.isEmpty { self.onStatus?("… " + String(trimmed.suffix(70)), true) }
        }
        transcriber = next
        queue.sync {
            self.feeding = next
            if let format = self.format { next.start(format: format) }
        }
    }

    private var idleLine: String {
        if let held = held { return "Heard: " + String(held.question.suffix(60)) + "  (Ctrl+Opt+Return answers)" }
        return auto ? "Listening for questions…" : "Listening… (Ctrl+Opt+Return answers)"
    }

    private func tick() {
        guard running else { return }
        let now = Date()
        // The assistant reading its own answer aloud is not the other person.
        if isOwnSoundPlaying?() == true {
            if !text.isEmpty { newSegment(); onStatus?(idleLine, false) }
            lastChange = now
            return
        }
        // Capture that is not allowed gives silence, not an error.
        if !heardAnySound, fileFeed == nil, now.timeIntervalSince(startedAt) > 20, Int(now.timeIntervalSince(startedAt)) % 20 == 0 {
            onStatus?("No sound heard yet. If a call is playing, allow audio recording in System Settings", false)
        }
        background.removeAll { now.timeIntervalSince($0.at) > backgroundLife }
        guard !text.isEmpty else { return }
        let verdict = QuestionGate.decide(
            text, quiet: now.timeIntervalSince(lastChange), soundQuiet: now.timeIntervalSince(lastSound))
        switch verdict {
        case .wait:
            return
        case .ask:
            let question = text
            dlog("assist: question at", String(format: "%.1f", now.timeIntervalSince(startedAt) - 0.5), "s:", question)
            log.append((now, "Them", question))
            newSegment()
            finished(question)
        case .keep:
            dlog("assist: kept as background:", text)
            log.append((now, "Them", text))
            background.append((text, now))
            newSegment()
        case .drop:
            dlog("assist: dropped:", text)
            log.append((now, "Them", text))
            newSegment()
        }
        onStatus?(idleLine, false)
    }

    private func withBackground(_ question: String) -> String {
        let lead = background.map { $0.text }.joined(separator: " ")
        background = []
        return lead.isEmpty ? question : lead + " " + question
    }

    private func finished(_ question: String) {
        let now = Date()
        // Asked again, or the recogniser heard the same words twice.
        if QuestionGate.normalised(question) == lastAsked, now.timeIntervalSince(lastAskedAt) < 120 {
            dlog("assist: same question again, ignored")
            return
        }
        let full = withBackground(question)
        if auto, now.timeIntervalSince(lastAskedAt) >= cooldown {
            ask(full, question: question)
        } else {
            held = (full, question)
        }
    }

    private func ask(_ full: String, question: String) {
        held = nil
        lastAsked = QuestionGate.normalised(question)
        lastAskedAt = Date()
        log.append((Date(), "Asked", question))
        // What you already said goes first, so a follow-up question makes sense.
        let said = spoken.map { $0.text }.joined(separator: " ")
        spoken = []
        onAsk?(said.isEmpty ? full : "(I just said: " + said + ") They said: " + full)
    }

    /// Your own words, from the microphone. They never trigger an answer.
    func heardMe(_ said: String) {
        guard running else { return }
        let now = Date()
        // With speakers the microphone hears the other person too.
        let theirs = ([text] + background.map { $0.text } + log.suffix(4).filter { $0.who == "Them" && now.timeIntervalSince($0.at) < 12 }.map { $0.text })
            .joined(separator: " ")
        if QuestionGate.isEcho(said, of: theirs) { dlog("assist: mic heard the speakers, ignored:", said); return }
        dlog("assist: you said:", said)
        log.append((now, "Me", said))
        spoken.append((said, now))
        spoken.removeAll { now.timeIntervalSince($0.at) > 180 }
        if spoken.count > 8 { spoken.removeFirst(spoken.count - 8) }
    }

    /// The session so far as plain text, one line per stretch of speech.
    func transcript() -> String {
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm:ss"
        return log.filter { $0.who != "Asked" }.map { "[\(clock.string(from: $0.at))] \($0.who): \($0.text)" }.joined(separator: "\n")
    }

    /// The shortcut: sends the waiting question, or whatever has been heard so far.
    /// Returns false when there is nothing to send.
    @discardableResult
    func answerNow() -> Bool {
        guard running else { return false }
        if let held = held {
            ask(held.full, question: held.question)
            return true
        }
        let current = text
        let lead = background.map { $0.text }.joined(separator: " ")
        let full = [lead, current].filter { !$0.isEmpty }.joined(separator: " ")
        guard !full.isEmpty else { return false }
        background = []
        if !current.isEmpty { log.append((Date(), "Them", current)); newSegment() }
        ask(full, question: full)
        return true
    }
}

// MARK: - The app's side

let assistLengths = ["Short", "Medium", "Detailed"]
let assistStyles = ["Key Points", "Words to Say"]

/// What the assistant is told once, in front of the first question of a chat.
func assistBrief(length: Int, style: Int) -> String {
    let shape: String
    switch (style, length) {
    case (1, 0): shape = "reply with the exact words I should say, in two sentences at most"
    case (1, 1): shape = "reply with the exact words I should say, in a short paragraph of three to five sentences"
    case (1, _): shape = "reply with the exact words I should say, as a full answer of up to two short paragraphs"
    case (_, 0): shape = "reply with what I should say: a direct answer in one sentence and nothing more unless it is essential"
    case (_, 1): shape = "reply with what I should say: a direct answer in one sentence first, then at most three short points I can expand on"
    default: shape = "reply with what I should say: a direct answer in one sentence first, then up to five points, each with a line of detail or an example"
    }
    return "I'm in a live conversation (an interview or a meeting). I'll paste what the other person says, as heard by "
        + "speech recognition, so expect small mistakes in the words. Where I add what I just said myself, take it into "
        + "account and don't repeat it. Each time, \(shape). First person, plain and conversational, no introduction and "
        + "no closing remarks. For a coding question give the approach in one line, then the code, then its complexity. "
        + "Use only facts from my notes below and never invent experience I don't have. If what I paste needs no answer, "
        + "reply with just a dash."
}

extension AppDelegate {
    var assistAuto: Bool {
        get { defaults.bool(forKey: "assistAuto") }
        set { defaults.set(newValue, forKey: "assistAuto") }
    }
    /// About you: background, experience.
    var assistNotes: String {
        get { defaults.string(forKey: "assistNotes") ?? "" }
        set { defaults.set(newValue, forKey: "assistNotes") }
    }
    /// About the conversation: the role, the company, the agenda.
    var assistRole: String {
        get { defaults.string(forKey: "assistRole") ?? "" }
        set { defaults.set(newValue, forKey: "assistRole") }
    }
    var assistLength: Int {
        get { defaults.object(forKey: "assistLength") == nil ? 1 : min(max(defaults.integer(forKey: "assistLength"), 0), 2) }
        set { defaults.set(newValue, forKey: "assistLength") }
    }
    var assistStyle: Int {
        get { min(max(defaults.integer(forKey: "assistStyle"), 0), 1) }
        set { defaults.set(newValue, forKey: "assistStyle") }
    }
    /// Transcribe the microphone too, so the assistant knows what you answered.
    var assistHearsMe: Bool {
        get { defaults.bool(forKey: "assistHearsMe") }
        set { defaults.set(newValue, forKey: "assistHearsMe") }
    }

    /// Whisper is this build's recogniser unless it is switched off.
    var assistWhisper: Bool {
        get { defaults.object(forKey: "assistWhisper") == nil ? true : defaults.bool(forKey: "assistWhisper") }
        set { defaults.set(newValue, forKey: "assistWhisper") }
    }

    @objc func toggleAssistWhisper() {
        if assist.running { return flash("Stop Live Assist to change how it transcribes", seconds: 4) }
        assistWhisper.toggle()
        refreshAssist()
        flash(assistWhisper ? "Live Assist will transcribe with Whisper" : "Live Assist will transcribe with macOS", seconds: 3)
    }

    @objc func toggleAssistHearsMe() {
        assistHearsMe.toggle()
        refreshAssist()
        if assist.running { assistHearsMe ? micStream.start() : micStream.stop() }
        flash(assistHearsMe ? "What you say will be passed along with each question" : "Your microphone is not listened to", seconds: 3)
    }

    @objc func chooseAssistLength(_ sender: NSMenuItem) {
        assistLength = sender.tag
        assistPrimed = false // the next question carries the new instruction
        refreshAssist()
    }

    @objc func chooseAssistStyle(_ sender: NSMenuItem) {
        assistStyle = sender.tag
        assistPrimed = false
        refreshAssist()
    }

    /// Starts listening, fetching the Whisper model first if it is wanted and missing.
    func startAssist() {
        assist.auto = assistAuto
        assist.useWhisper = assistWhisper
        let begin = {
            self.assist.start()
            if self.assistHearsMe { self.micStream.start() }
            self.refreshAssist()
        }
        guard assistWhisper, !WhisperModel.isDownloaded else { return begin() }
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "Downloading the Whisper model (190 MB)…"
        WhisperModel.shared.fetch(progress: { [weak self] fraction in
            self?.statusLabel.stringValue = "Downloading the Whisper model… \(Int(fraction * 100))%"
        }, done: { [weak self] problem in
            guard let self = self else { return }
            if let problem = problem {
                // Listening still starts, with the recogniser that needs no download.
                self.flash(problem + ". Using macOS transcription", seconds: 6)
                self.assist.useWhisper = false
            }
            begin()
        })
    }

    func setUpAssist() {
        assist.auto = assistAuto
        assist.onStatus = { [weak self] line, hearing in
            guard let self = self, self.assist.running || line.isEmpty else { return }
            self.statusLabel.textColor = hearing ? .white : .secondaryLabelColor
            self.statusLabel.stringValue = line
        }
        assist.onAsk = { [weak self] question in self?.putToAssistant(question) }
        assist.onStopped = { [weak self] why in
            self?.micStream.stop()
            self?.refreshAssist()
            self?.flash(why, seconds: 6)
        }
        assist.isOwnSoundPlaying = listener.isOwnSoundPlaying
        micStream.onUtterance = { [weak self] said in self?.assist.heardMe(said) }
        micStream.onUnavailable = { [weak self] in
            self?.flash("The microphone can't be used, so what you say is not passed along", seconds: 5)
        }
        refreshAssist()
        if environment["GLASS_DEBUG_ASSIST_LIVE"] != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) {
                self.assist.auto = true
                self.assistPrimed = false
                self.assist.useWhisper = environment["GLASS_DEBUG_ASSIST_WHISPER"] != nil
                self.assist.start()
                self.refreshAssist()
            }
        }
        if let path = environment["GLASS_DEBUG_ASSIST_FILE"] {
            if environment["GLASS_DEBUG_ASSIST_AUTO"] != nil { assist.auto = true }
            DispatchQueue.main.asyncAfter(deadline: .now() + (Double(environment["GLASS_DEBUG_ASSIST_DELAY"] ?? "") ?? 6)) {
                self.assistPrimed = false
                self.assist.useWhisper = environment["GLASS_DEBUG_ASSIST_WHISPER"] != nil
                self.assist.start(file: URL(fileURLWithPath: path))
                // A second recording stands in for the microphone.
                if let mic = environment["GLASS_DEBUG_ASSIST_MIC_FILE"] { self.micStream.start(file: URL(fileURLWithPath: mic)) }
                self.refreshAssist()
            }
            if let wait = Double(environment["GLASS_DEBUG_ASSIST_TRANSCRIPT"] ?? "") {
                DispatchQueue.main.asyncAfter(deadline: .now() + wait) { dlog("transcript:\n" + self.assist.transcript()) }
            }
        }
        if let wait = Double(environment["GLASS_DEBUG_NOTES"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self.showAssistNotes() }
        }
        if let wait = Double(environment["GLASS_DEBUG_SCREEN_ASK"] ?? "") {
            DispatchQueue.main.asyncAfter(deadline: .now() + wait) { self.askAboutScreen() }
        }
    }

    func refreshAssist() {
        let on = assist.running
        assistItem?.title = on ? "Stop Live Assist" : "Start Live Assist"
        assistAutoItem?.state = assistAuto ? .on : .off
        assistWhisperItem?.state = assistWhisper ? .on : .off
        assistMeItem?.state = assistHearsMe ? .on : .off
        for item in assistLengthItems { item.state = item.tag == assistLength ? .on : .off }
        for item in assistStyleItems { item.state = item.tag == assistStyle ? .on : .off }
        if let button = assistButton {
            setSymbol(button, on ? "ear.fill" : "ear", tint: on ? .controlAccentColor : .secondaryLabelColor)
        }
    }

    @objc func toggleAssist() {
        if assist.running {
            assist.stop()
            micStream.stop()
            if assistPausedAutoListen { assistPausedAutoListen = false; listener.setAutoListen(true) }
        } else {
            guard listener.state == .idle || listener.state == .armed else {
                return flash("Finish the recording first, then start Live Assist", seconds: 4)
            }
            // The two would both act on the same sound.
            if autoListen { assistPausedAutoListen = true; listener.setAutoListen(false) }
            assistPrimed = false
            startAssist()
        }
        refreshAssist()
    }

    @objc func toggleAssistAuto() {
        assistAuto.toggle()
        assist.auto = assistAuto
        refreshAssist()
        flash(assistAuto ? "Questions are sent as soon as they are heard" : "Questions wait for Control+Option+Return", seconds: 3)
    }

    @objc func answerNow() {
        guard assist.running else { return flash("Live Assist is off. Start it with Control+Option+A", seconds: 4) }
        if !assist.answerNow() { flash("Nothing has been heard yet", seconds: 2) }
    }

    /// The instruction and notes that go in front of the first question of a chat.
    func assistOpening() -> String {
        var opening = assistBrief(length: assistLength, style: assistStyle)
        let notes = assistNotes.trimmingCharacters(in: .whitespacesAndNewlines)
        let role = assistRole.trimmingCharacters(in: .whitespacesAndNewlines)
        if !notes.isEmpty { opening += " About me: " + String(notes.prefix(8000)) }
        if !role.isEmpty { opening += " About this conversation: " + String(role.prefix(6000)) }
        return opening
    }

    /// Types the question into the page and sends it, with the notes in front
    /// of the first one of a chat.
    func putToAssistant(_ question: String) {
        var message = question
        if !assistPrimed { message = assistOpening() + " The first thing they said: " + question }
        // One line: a line break in the input box can send a half-typed message.
        message = message.split(whereSeparator: { $0.isNewline }).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: " ")
        dlog("assist ask:", assistPrimed ? message : "[opening, \(message.count) characters] " + question)
        if environment["GLASS_DEBUG_ASSIST_DRY"] != nil { assistPrimed = true; return }
        let short = String(question.suffix(50))
        webView.callAsyncJavaScript(
            "return window.__glass && window.__glass.ask ? await window.__glass.ask(text, 20000) : 'no-input'",
            arguments: ["text": message], in: nil, in: .page) { [weak self] result in
            guard let self = self else { return }
            var outcome = "failed"
            if case .success(let value) = result, let value = value as? String { outcome = value }
            dlog("assist sent:", outcome)
            switch outcome {
            case "sent":
                self.assistPrimed = true
                self.flash("Asked: " + short, seconds: 3)
            case "draft":
                self.flash("Your own text is in the box, so the question was not sent", seconds: 5)
            case "typed":
                self.flash("The question is in the box, but the page would not send it", seconds: 5)
            default:
                self.flash("No input box on this page for the question", seconds: 4)
            }
        }
    }

    // MARK: Transcript

    @objc func copyTranscript() {
        let text = assist.transcript()
        guard !text.isEmpty else { return flash("Nothing has been heard in this session", seconds: 3) }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        flash("Transcript copied", seconds: 2)
    }

    @objc func saveTranscript() {
        let text = assist.transcript()
        guard !text.isEmpty else { return flash("Nothing has been heard in this session", seconds: 3) }
        let panel = NSSavePanel()
        let stamp = DateFormatter()
        stamp.dateFormat = "yyyy-MM-dd HH.mm"
        panel.nameFieldStringValue = "Conversation \(stamp.string(from: Date())).txt"
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [weak self] answer in
            guard answer == .OK, let url = panel.url else { return }
            do { try text.write(to: url, atomically: true, encoding: .utf8); self?.flash("Transcript saved", seconds: 2) }
            catch { self?.flash("Couldn't save the transcript: \(error.localizedDescription)", seconds: 5) }
        }
    }

    // MARK: Notes

    private func notesBox(_ title: String, _ value: String) -> (NSView, NSTextView) {
        let label = NSTextField(labelWithString: title)
        label.font = .systemFont(ofSize: 12, weight: .medium)
        let scroll = NSTextView.scrollableTextView()
        scroll.borderType = .bezelBorder
        let textView = scroll.documentView as! NSTextView
        textView.font = .systemFont(ofSize: 13)
        textView.isRichText = false
        textView.string = value
        textView.textContainerInset = NSSize(width: 4, height: 6)
        let stack = NSStackView(views: [label, scroll])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 4
        scroll.translatesAutoresizingMaskIntoConstraints = false
        scroll.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
        scroll.heightAnchor.constraint(greaterThanOrEqualToConstant: 110).isActive = true
        return (stack, textView)
    }

    @objc func showAssistNotes() {
        if let open = notesWindow { open.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true); return }
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 480, height: 460),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        panel.title = "Notes for Live Assist"
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false // it stays while you copy from another app
        let label = NSTextField(wrappingLabelWithString:
            "Both are sent to the assistant in front of the first question of each Live Assist session.")
        label.font = .systemFont(ofSize: 12)
        label.textColor = .secondaryLabelColor
        let (meBox, meText) = notesBox("About you: your background and experience", assistNotes)
        let (roleBox, roleText) = notesBox("About this conversation: the role, the company, the agenda", assistRole)
        notesText = meText
        roleNotesText = roleText
        let save = NSButton(title: "Save", target: self, action: #selector(saveAssistNotes))
        save.keyEquivalent = "\r"
        let row = NSStackView(views: [NSView(), save])
        let stack = NSStackView(views: [label, meBox, roleBox, row])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 12
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        var rules = [
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            meBox.heightAnchor.constraint(equalTo: roleBox.heightAnchor),
        ]
        for view in [label, meBox, roleBox, row] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            rules.append(view.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -28))
        }
        NSLayoutConstraint.activate(rules)
        panel.contentView = content
        panel.center()
        notesWindow = panel
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func saveAssistNotes() {
        if let text = notesText?.string { assistNotes = text }
        if let text = roleNotesText?.string { assistRole = text }
        assistPrimed = false // the next question carries the new notes
        notesWindow?.close()
        flash("Notes saved", seconds: 2)
    }
}
