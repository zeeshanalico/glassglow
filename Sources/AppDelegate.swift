import Cocoa
import WebKit
import ServiceManagement
import Carbon.HIToolbox

/// A clear strip over the top of the page. In zen the page runs up under the
/// title bar and would swallow the clicks there; this keeps that band a
/// handle for moving the window (double-click acts as on any title bar).
final class DragStrip: NSView {
    override func mouseDown(with event: NSEvent) {
        guard let window = window else { return }
        if event.clickCount == 2 {
            switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
            case "Minimize": window.performMiniaturize(nil)
            case "None": break
            default: window.performZoom(nil)
            }
        } else {
            window.performDrag(with: event)
        }
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }
}

/// A title-bar icon. It shows the pointing hand while the mouse is over it,
/// also when the page underneath keeps setting its own cursor.
final class TitleButton: NSButton {
    private var area: NSTrackingArea?
    override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = area { removeTrackingArea(area) }
        let fresh = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .mouseMoved, .cursorUpdate, .activeAlways],
                                   owner: self, userInfo: nil)
        addTrackingArea(fresh)
        area = fresh
    }
    override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseEntered(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseMoved(with event: NSEvent) { NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { NSCursor.arrow.set() }

    // In a narrow window the icons fill the whole top bar, leaving nowhere to
    // take hold of it. So a press that moves drags the window, and only a
    // press released in place counts as a click.
    override func mouseDown(with event: NSEvent) {
        guard let window = window, isEnabled else { return }
        let start = event.locationInWindow
        isHighlighted = true
        defer { isHighlighted = false }
        while let next = window.nextEvent(matching: [.leftMouseUp, .leftMouseDragged]) {
            if next.type == .leftMouseUp {
                if bounds.contains(convert(next.locationInWindow, from: nil)) { sendAction(action, to: target) }
                return
            }
            let moved = hypot(next.locationInWindow.x - start.x, next.locationInWindow.y - start.y)
            if moved > 3 {
                isHighlighted = false
                window.performDrag(with: event)
                return
            }
        }
    }
}

/// The status text. It shows and hides its pill by itself, and keeps to
/// colours that read on the pill's dark background.
final class StatusField: NSTextField {
    private var turn = 0
    // The pill fades in with its first words and out after its last; the words
    // stay in it while it fades, so it does not shrink to a dot on the way out.
    override var stringValue: String {
        get { super.stringValue }
        set {
            turn += 1
            guard let pill = superview else { super.stringValue = newValue; return }
            let quick = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            if newValue.isEmpty {
                guard !pill.isHidden, !quick else { super.stringValue = ""; pill.isHidden = true; return }
                let mine = turn
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.18
                    pill.animator().alphaValue = 0
                }, completionHandler: { [weak self] in
                    guard let self = self, self.turn == mine else { return }
                    self.setRaw("")
                    pill.isHidden = true
                })
            } else {
                super.stringValue = newValue
                if pill.isHidden { pill.alphaValue = quick ? 1 : 0; pill.isHidden = false }
                NSAnimationContext.runAnimationGroup { context in
                    context.duration = quick ? 0 : 0.15
                    pill.animator().alphaValue = 1
                }
            }
        }
    }
    private func setRaw(_ text: String) { super.stringValue = text }
    override var textColor: NSColor? {
        get { super.textColor }
        set { super.textColor = newValue == .systemRed ? NSColor(red: 1, green: 0.5, blue: 0.47, alpha: 1) : .white }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, WKScriptMessageHandler {
    var window: NSWindow!
    var webView: WKWebView!
    var hotKeyRef: EventHotKeyRef?
    var downloadTargets: [ObjectIdentifier: URL] = [:]
    var popups: [NSWindow] = []
    var loadingObservation: NSKeyValueObservation?

    let listener = Listener()
    let assist = LiveAssist()
    var assistItem: NSMenuItem?
    var assistAutoItem: NSMenuItem?
    var assistWhisperItem: NSMenuItem?
    var assistMeItem: NSMenuItem?
    var assistLengthItems: [NSMenuItem] = []
    var assistStyleItems: [NSMenuItem] = []
    let micStream = MicStream()
    var roleNotesText: NSTextView?
    var screenAskBusy = false
    var assistButton: NSButton?
    /// The notes have gone to the assistant in this Live Assist session.
    var assistPrimed = false
    var assistPausedAutoListen = false
    var notesWindow: NSWindow?
    var notesText: NSTextView?
    var ranListenTests = false
    var ranDebugAfterLoad = false
    var wentToSecondURL = false
    var providerButton: NSButton!
    var providerItem: NSMenuItem?
    var sidebarOpen = false
    var wantedCursor: NSCursor?
    var forcedCursor = false
    var panelHost: NSView!
    var panelViews: [NSVisualEffectView] = []
    var loginItem: NSMenuItem?
    var lastPanels: [[Double]] = []
    var maskCache: [CGFloat: NSImage] = [:]
    var textButton: NSButton!
    var textItems: [NSMenuItem] = []
    let textModes = ["default", "white", "black", "outline"]
    let textModeNames = ["The Page's Own Colours", "White", "Black", "White with Dark Outline"]
    /// Which colour the page's text is forced to (an index into textModes).
    var textMode: Int {
        get { min(max(defaults.integer(forKey: "textMode"), 0), 3) }
        set { defaults.set(newValue, forKey: "textMode") }
    }
    var onChatGPT = true // a glass page (ChatGPT or Google AI Mode); false on any other site, such as a sign-in page
    var menuSliders: [Selector: NSSlider] = [:]
    var headerKept = false // signed out: the page's header (with Log in) stays visible
    var topNormal: NSLayoutConstraint!
    var topZen: NSLayoutConstraint!
    var recordButton: NSButton!
    var zenButton: NSButton!
    var controlsPopover: NSPopover?
    var statusLabel: NSTextField!
    var listenItem: NSMenuItem!
    var autoListenItem: NSMenuItem!
    var voiceStopItem: NSMenuItem!
    var autoSendItem: NSMenuItem!

    // Live transcription: only one update runs at a time; newer text replaces a waiting one.
    var installPending = false
    var liveSessionShown = 0
    var liveBusy = false
    var pageLeft = 0
    var healthTurn = 0
    var tips: [ObjectIdentifier: (NSButton, String)] = [:]
    var shareItem: NSMenuItem?
    var captureReadings = 0
    var lastMicrophoneUse = Date.distantPast
    var captureSeen = false
    var hidForCapture = false
    var warnedAbout = Set<String>()
    var healthItem: NSMenuItem?
    var updateItem: NSMenuItem?
    var autoUpdateItem: NSMenuItem?
    var updateURL: URL?
    var updateCheckRunning = false
    var updateAlertShowing = false
    var pendingUpdate: (String, String?)?
    var zenTurn = 0
    var windowTurn = 0
    var privateItem: NSMenuItem?
    var shownListenState: Listener.State?
    var liveWaiting: (String, Int, Bool)?


    var root: NSView!
    var backdrop: NSView?
    var leading: NSLayoutConstraint!
    var sidebarWidth: CGFloat = 0
    var sidebarItem: NSMenuItem!
    var zenItem: NSMenuItem!
    var styleItems: [NSMenuItem] = []

    let defaults = UserDefaults.standard

    /// How solid the page's own background colour is, 0 (clear) to 100.
    var glassPercent: Double {
        get { defaults.object(forKey: "baseOpacity") as? Double ?? 0 }
        set { defaults.set(newValue, forKey: "baseOpacity") }
    }
    var sidebarHidden: Bool {
        get { defaults.object(forKey: "sidebarHidden") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "sidebarHidden") }
    }
    var zen: Bool {
        get { defaults.object(forKey: "zen") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "zen") }
    }
    var autoListen: Bool {
        get { defaults.bool(forKey: "autoListen") }
        set { defaults.set(newValue, forKey: "autoListen") }
    }
    var stopOnVoice: Bool {
        get { defaults.object(forKey: "stopOnVoice") as? Bool ?? true }
        set { defaults.set(newValue, forKey: "stopOnVoice") }
    }
    var autoSend: Bool {
        get { defaults.bool(forKey: "autoSend") }
        set { defaults.set(newValue, forKey: "autoSend") }
    }
    /// 0 frosted, 1 liquid glass, 2 clear liquid glass, 3 adjustable blur
    var glassStyle: Int {
        get { defaults.object(forKey: "glassStyleV2") as? Int ?? 3 }
        set { defaults.set(newValue, forKey: "glassStyleV2") }
    }
    /// Blur strength for the adjustable style, 0 (none) to 60.
    var blurRadius: Double {
        get { defaults.object(forKey: "blurRadius") as? Double ?? 8 }
        set { defaults.set(newValue, forKey: "blurRadius") }
    }

    // MARK: Launch

    func applicationWillTerminate(_ notification: Notification) {
        assist.stop()
        micStream.stop()
        listener.cancel() // stops the tap and removes a half-made recording
    }

    /// Recordings left in the temporary folder by a run that did not exit cleanly.
    func sweepOldRecordings() {
        let folder = FileManager.default.temporaryDirectory
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        for name in names where name.hasPrefix("glasschat-") && name.hasSuffix(".caf") {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        sweepOldRecordings()
        sidebarHidden = true // every launch starts in the clean, sidebar-less layout
        hideWindowsFromSharing = hiddenFromSharing // before the first window exists
        buildWindow()
        buildMenu()
        setUpListener()
        setUpAssist()
        watchCursor()
        registerHotKey()
        startUpdateChecks()
        startPrivacy()
        debugPopMenu()
        let start = environment["GLASS_DEBUG_URL"].flatMap(URL.init(string:)) ?? homeURL
        webView.load(URLRequest(url: start))
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window.makeKeyAndOrderFront(nil)
        return true
    }

    // MARK: Window

    func buildWindow() {
        window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 760),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.title = appName
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isOpaque = false
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 260, height: 180)
        window.delegate = self

        root = NSView()
        root.wantsLayer = true
        // A nearly invisible fill, so clicks on clear areas still reach the window.
        root.layer?.backgroundColor = NSColor(white: 0.5, alpha: 0.02).cgColor
        window.contentView = root

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.applicationNameForUserAgent = "Version/26.0 Safari/605.1.15"
        config.preferences.javaScriptCanOpenWindowsAutomatically = true
        config.preferences.isElementFullscreenEnabled = true
        config.userContentController.add(self, name: "glass")
        installGlassScript(into: config.userContentController)

        webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = .clear
        webView.isInspectable = debugLog // Web Inspector only for debugging runs
        // Text starts at 75% so the window can be kept small.
        webView.pageZoom = CGFloat(defaults.object(forKey: "textZoom") as? Double ?? 0.75)
        webView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(webView)

        // Keep the page below the title bar so the traffic lights stay clear
        // and the bar remains a drag handle.
        let guide = window.contentLayoutGuide as! NSLayoutGuide
        leading = webView.leadingAnchor.constraint(equalTo: root.leadingAnchor)
        NSLayoutConstraint.activate([
            leading,
            webView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            webView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
        ])
        // In zen mode the page fills the whole window, under the title bar.
        panelHost = NSView(frame: root.bounds)
        panelHost.autoresizingMask = [.width, .height]
        root.addSubview(panelHost, positioned: .below, relativeTo: webView)
        let strip = DragStrip()
        strip.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(strip, positioned: .above, relativeTo: webView)
        NSLayoutConstraint.activate([
            strip.topAnchor.constraint(equalTo: root.topAnchor),
            strip.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            strip.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            strip.bottomAnchor.constraint(equalTo: guide.topAnchor),
        ])
        // The band is a handle whatever lies in or under it (the page in zen,
        // the icon row's gaps): a press there that is not on a control moves
        // the window. Caught before any view sees it, so nothing can swallow it.
        NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self = self, let window = self.window, event.window === window,
                  let frame = window.contentView?.superview else { return event }
            let point = event.locationInWindow
            guard point.y >= window.contentLayoutRect.maxY, !window.styleMask.contains(.fullScreen) else { return event }
            // Near the edges the press is a resize, and on a button it is a click.
            let edge: CGFloat = 5
            guard point.x > edge, point.x < frame.bounds.width - edge, point.y < frame.bounds.height - edge else { return event }
            var hit = frame.hitTest(point)
            while let view = hit {
                if view is NSControl { return event }
                hit = view.superview
            }
            if event.clickCount == 2 {
                switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
                case "Minimize": window.performMiniaturize(nil)
                case "None": break
                default: window.performZoom(nil)
                }
            } else {
                window.performDrag(with: event)
            }
            return nil
        }
        topNormal = webView.topAnchor.constraint(equalTo: guide.topAnchor)
        topZen = webView.topAnchor.constraint(equalTo: root.topAnchor)
        applyZenLayout()
        applyGlassStyle()

        // A small spinner in the title bar while a page is loading, so the
        // clear window never looks dead during sign-in redirects.
        let spinner = NSProgressIndicator()
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false

        // Buttons in the title bar: sidebar, look (opacity and blur), zen, record.
        let sidebarButton = titleButton("sidebar.left", "Show or hide the sidebar (Cmd+Shift+S)", #selector(toggleSidebar))
        let lookButton = titleButton("circle.lefthalf.filled", "Background opacity and blur", #selector(showLookControls(_:)))
        zenButton = titleButton("leaf", "Zen mode (Ctrl+Cmd+Z)", #selector(toggleZen))
        recordButton = titleButton("record.circle", "Record the Mac's sound and add it to the chat (Ctrl+Option+R)", #selector(toggleListening))
        let earButton = titleButton("ear", "Live Assist: listen to a call and answer its questions (Ctrl+Option+A)", #selector(toggleAssist))
        assistButton = earButton
        textButton = titleButton("textformat", "Text colour", #selector(cycleTextMode))
        providerButton = titleButton("arrow.left.arrow.right", "Switch between ChatGPT and Google", #selector(switchProvider))
        let stack = NSStackView(views: [spinner, providerButton, sidebarButton, lookButton, textButton, zenButton, recordButton, earButton])
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        // A title-bar accessory needs a fixed-size view to lay out in.
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 236, height: 28))
        holder.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.trailingAnchor.constraint(equalTo: holder.trailingAnchor, constant: -10),
            stack.centerYAnchor.constraint(equalTo: holder.centerYAnchor),
        ])
        let accessory = NSTitlebarAccessoryViewController()
        accessory.layoutAttribute = .trailing
        accessory.view = holder
        window.addTitlebarAccessoryViewController(accessory)
        refreshButtons()

        // Status messages ("Recording 0:05", "Transcribing…") show in a small
        // dark pill just under the title bar, so they are readable over any
        // background and fit at any window width.
        let pill = NSView()
        pill.wantsLayer = true
        pill.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.62).cgColor
        pill.layer?.cornerRadius = 9
        pill.layer?.zPosition = 10
        pill.isHidden = true
        pill.translatesAutoresizingMaskIntoConstraints = false
        statusLabel = StatusField(labelWithString: "")
        statusLabel.font = .systemFont(ofSize: 11, weight: .medium)
        statusLabel.textColor = .white
        statusLabel.lineBreakMode = .byTruncatingTail
        statusLabel.translatesAutoresizingMaskIntoConstraints = false
        statusLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        pill.addSubview(statusLabel)
        root.addSubview(pill, positioned: .above, relativeTo: nil)
        NSLayoutConstraint.activate([
            statusLabel.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 9),
            statusLabel.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -9),
            statusLabel.topAnchor.constraint(equalTo: pill.topAnchor, constant: 3),
            statusLabel.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -3),
            pill.centerXAnchor.constraint(equalTo: root.centerXAnchor),
            pill.topAnchor.constraint(equalTo: guide.topAnchor, constant: 6),
            pill.widthAnchor.constraint(lessThanOrEqualTo: root.widthAnchor, constant: -20),
        ])

        loadingObservation = webView.observe(\.isLoading, options: [.initial, .new]) { view, _ in
            if view.isLoading { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        }

        window.center()
        window.sharingType = hiddenFromSharing ? .none : .readOnly
        // Windows that open later (the look popover) follow the same setting.
        NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { [weak self] note in
            guard let self = self, let w = note.object as? NSWindow, w !== self.window else { return }
            w.sharingType = self.hiddenFromSharing ? .none : .readOnly
        }
        if environment["GLASS_DEBUG_CORNER"] != nil {
            // A test copy: keep it out of the way and leave the saved frame alone.
            window.setFrame(NSRect(x: 30, y: 120, width: 330, height: 400), display: false)
            // Tests run behind other windows; the page should not slow down for that.
            if webView.responds(to: Selector(("_setWindowOcclusionDetectionEnabled:"))) {
                webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
            }
        } else {
            window.setFrameAutosaveName("GlassChatMainWindow")
        }
        // The window is rebuilt on every launch, so macOS has nothing to restore
        // (and should not ask about reopening windows after a crash).
        window.isRestorable = false
    }

    /// Runs one of the page script's own functions, if the page has the script.
    func page(_ call: String) {
        webView.evaluateJavaScript("window.__glass && window.__glass.\(call)")
    }

    /// A short message in the status pill that clears itself.
    func flash(_ text: String, seconds: Double = 2) {
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = text
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            if self?.statusLabel.stringValue == text { self?.statusLabel.stringValue = "" }
        }
    }

    /// The next page to load should start with the current settings. Changes
    /// that come many times a second (a slider being dragged) cost one install.
    func settingsChanged() {
        guard !installPending else { return }
        installPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self = self else { return }
            self.installPending = false
            self.installGlassScript(into: self.webView.configuration.userContentController)
        }
    }

    /// Installs the page script with the current settings filled in.
    @discardableResult
    func installGlassScript(into controller: WKUserContentController) -> String {
        controller.removeAllUserScripts()
        let source = glassScript
            .replacingOccurrences(of: "__ALPHA__", with: String(Int(glassPercent)))
            .replacingOccurrences(of: "__ZEN__", with: zen ? "true" : "false")
            .replacingOccurrences(of: "__HIDESB__", with: sidebarHidden ? "true" : "false")
            .replacingOccurrences(of: "__TOP__", with: String(Int(topInset)))
            .replacingOccurrences(of: "__TEXT__", with: textModes[textMode])
        controller.addUserScript(
            WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        return source
    }

    // MARK: Fades

    var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }

    /// Fades the page out or in. Used around switches that rearrange the page,
    /// so the rearranging itself is never seen.
    func fadePage(to alpha: CGFloat, over seconds: Double, then done: (() -> Void)? = nil) {
        guard !reduceMotion else { webView.alphaValue = alpha; done?(); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = seconds
            context.timingFunction = CAMediaTimingFunction(name: alpha < 0.5 ? .easeIn : .easeOut)
            webView.animator().alphaValue = alpha
        }, completionHandler: done)
    }

    /// Fades the page out before a new one is loaded into the window. It comes
    /// back when that page has arrived, or after a few seconds whatever happens.
    func leavePage(then load: @escaping () -> Void) {
        pageLeft += 1
        let mine = pageLeft
        fadePage(to: 0, over: 0.12) { [weak self] in
            load()
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                guard let self = self, self.pageLeft == mine else { return }
                self.arrivePage()
            }
        }
    }

    func arrivePage() {
        guard webView.alphaValue < 1 else { return }
        pageLeft += 1
        fadePage(to: 1, over: 0.2)
    }

    func titleButton(_ symbol: String, _ help: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage()
        let button = TitleButton(image: image, target: self, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        setTip(button, help)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return button
    }

    func setSymbol(_ button: NSButton, _ symbol: String, tint: NSColor) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: tips[ObjectIdentifier(button)]?.1)
        button.contentTintColor = tint
    }

    /// The title-bar button steps through the choices; the View menu picks one directly.
    @objc func cycleTextMode() { setTextMode((textMode + 1) % textModes.count) }
    @objc func chooseTextMode(_ sender: NSMenuItem) { setTextMode(sender.tag) }
    func setTextMode(_ mode: Int) {
        textMode = mode
        page("setText('\(textModes[textMode])')")
        settingsChanged()
        refreshButtons()
        // Say which one is on, since the change itself can be subtle.
        flash("Text: " + textModeNames[textMode])
    }

    func refreshButtons() {
        let mode = textMode
        setTip(textButton, "Text colour: " + textModeNames[mode] + " (click to change)")
        textButton.contentTintColor = [NSColor.secondaryLabelColor, .white, .black, .controlAccentColor][mode]
        for item in textItems { item.state = item.tag == mode ? .on : .off }
        setSymbol(zenButton, zen ? "leaf.fill" : "leaf", tint: zen ? .controlAccentColor : .secondaryLabelColor)
        let recording = listener.state == .recording
        let processing = listener.state == .processing
        setSymbol(recordButton, recording ? "stop.circle.fill" : processing ? "xmark.circle" : "record.circle",
                  tint: recording ? .systemRed : .secondaryLabelColor)
        // The red button breathes while a recording runs.
        recordButton.wantsLayer = true
        let pulsing = recordButton.layer?.animation(forKey: "pulse") != nil
        if recording, !pulsing, !reduceMotion {
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.4
            pulse.duration = 0.8
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            recordButton.layer?.add(pulse, forKey: "pulse")
        } else if !recording, pulsing {
            recordButton.layer?.removeAnimation(forKey: "pulse")
        }
    }

    /// Zen with the sidebar closed: the page runs up under the title bar.
    // The page keeps its full height while the sidebar is open (the sidebar
    // gets top padding instead), so opening it does not make the page jump.
    var fullZen: Bool { zen && onChatGPT && !headerKept }

    /// Title-bar height over the page, in page pixels; 0 when the page sits below it.
    var topInset: CGFloat {
        // Called while the window is still being built, so nothing is assumed.
        guard fullZen, let window = window, let web = webView, let content = window.contentView else { return 0 }
        let bar = content.frame.height - window.contentLayoutRect.height
        return (bar / max(web.pageZoom, 0.1)).rounded()
    }

    func applyZenLayout() {
        topNormal.isActive = false
        topZen.isActive = false
        (fullZen ? topZen : topNormal)?.isActive = true
        let source = installGlassScript(into: webView.configuration.userContentController)
        // Swapping the script while a page is arriving can leave that page
        // without it, so it is also run directly; it does nothing if already there.
        if isGlassPage(webView.url) { webView.evaluateJavaScript(source) }
        page("setTopInset(\(Int(topInset)))")
    }

    /// A small panel under the title-bar button with the opacity and blur sliders.
    @objc func showLookControls(_ sender: NSButton) {
        if let open = controlsPopover, open.isShown { return open.close() }
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 230, height: 104))
        func row(_ title: String, _ y: CGFloat, _ value: Double, _ max: Double, _ action: Selector) {
            let label = NSTextField(labelWithString: title)
            label.font = .systemFont(ofSize: 11)
            label.textColor = .secondaryLabelColor
            label.frame = NSRect(x: 16, y: y + 22, width: 200, height: 14)
            let slider = NSSlider(value: value, minValue: 0, maxValue: max, target: self, action: action)
            slider.isContinuous = true
            slider.frame = NSRect(x: 14, y: y, width: 202, height: 22)
            box.addSubview(label)
            box.addSubview(slider)
        }
        row("Background opacity", 54, glassPercent, 100, #selector(opacityChanged(_:)))
        row("Blur", 8, blurRadius, 60, #selector(blurChanged(_:)))
        let controller = NSViewController()
        controller.view = box
        let popover = NSPopover()
        popover.contentViewController = controller
        popover.behavior = .transient
        popover.show(relativeTo: sender.bounds, of: sender, preferredEdge: .minY)
        controlsPopover = popover
    }

    /// Swaps the material behind the page.
    func applyGlassStyle() {
        backdrop?.removeFromSuperview()
        backdrop = nil
        var view: NSView?
        switch glassStyle {
        case 1, 2:
            if #available(macOS 26.0, *) {
                let glass = NSGlassEffectView()
                glass.style = glassStyle == 2 ? .clear : .regular
                glass.cornerRadius = 0
                view = glass
            } else {
                fallthrough
            }
        case 0:
            let frost = NSVisualEffectView()
            frost.material = .hudWindow
            frost.blendingMode = .behindWindow
            frost.state = .active
            view = frost
        default:
            view = nil
        }
        if let view = view {
            view.frame = root.bounds
            view.autoresizingMask = [.width, .height]
            root.addSubview(view, positioned: .below, relativeTo: panelHost)
            backdrop = view
        }
        let radius = glassStyle == 3 ? Int(blurRadius) : 0
        let status = CGSSetWindowBackgroundBlurRadius(CGSMainConnectionID(), window.windowNumber, radius)
        if environment["GLASS_DEBUG_SNAPSHOT"] != nil {
            print("GLASS_BLUR radius", radius, "status", status)
        }
        window.invalidateShadow()
        for (i, item) in styleItems.enumerated() { item.state = i == glassStyle ? .on : .off }
    }

    /// Slides the page left so the sidebar sits outside the window.
    func applySidebar() {
        // The page reports CSS pixels; the window works in points.
        // sidebarWidth is the slim rail a closed sidebar leaves; 0 while it is open.
        leading.constant = -(sidebarWidth * webView.pageZoom).rounded()
    }

    // MARK: Cursor

    /// The page says which cursor it wants under the mouse (a hand over
    /// buttons and links). WebKit does not reliably show it in a see-through
    /// window, so the app sets it itself.
    func cursor(named name: String) -> NSCursor? {
        switch name {
        case "pointer": return .pointingHand
        case "text", "vertical-text": return .iBeam
        case "grab": return .openHand
        case "grabbing": return .closedHand
        case "not-allowed", "no-drop": return .operationNotAllowed
        case "crosshair": return .crosshair
        case "ew-resize", "e-resize", "w-resize", "col-resize": return .resizeLeftRight
        case "ns-resize", "n-resize", "s-resize", "row-resize": return .resizeUpDown
        default: return nil
        }
    }

    func applyCursor() {
        guard let window = window, window.isKeyWindow || NSApp.isActive else { return }
        let point = window.mouseLocationOutsideOfEventStream
        guard let hit = window.contentView?.hitTest(point), hit === webView || hit.isDescendant(of: webView) else { return }
        if let wanted = wantedCursor {
            if NSCursor.current !== wanted { wanted.set() }
            forcedCursor = true
        } else if forcedCursor {
            forcedCursor = false
            NSCursor.arrow.set()
        }
    }

    func watchCursor() {
        NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseUp, .leftMouseDragged, .scrollWheel]) { [weak self] event in
            // After the event has been handled, so nothing resets it straight away.
            if let self = self, event.window === self.window, self.wantedCursor != nil || self.forcedCursor {
                DispatchQueue.main.async { self.applyCursor() }
            }
            return event
        }
        if debugLog { debugWatchCursor() }
    }

    // MARK: Panels

    /// Draws a light, fixed blur behind each panel the page reports (sidebar,
    /// input box, menus), independent of the sliders that shape the main area.
    /// Rectangles are [x, y, width, height, corner radius] in page pixels.
    func showPanels(_ rects: [[Double]]) {
        let zoom = webView.pageZoom
        let frame = webView.frame
        dlog("panels:", rects, "web frame:", frame)
        while panelViews.count < rects.count {
            let view = NSVisualEffectView()
            view.material = .hudWindow
            view.blendingMode = .behindWindow
            view.state = .active
            view.alphaValue = 0.35 // a light touch: enough blur to read over, little tint
            panelHost.addSubview(view)
            panelViews.append(view)
        }
        // Surplus blur views are taken out altogether: one that is only hidden
        // can leave its blurred shape behind where the panel used to be.
        while panelViews.count > rects.count { panelViews.removeLast().removeFromSuperview() }
        for (index, view) in panelViews.enumerated() {
            guard rects[index].count >= 5 else { view.frame = .zero; view.isHidden = true; continue }
            let r = rects[index].map { CGFloat($0) * zoom }
            view.frame = NSRect(x: frame.minX + r[0], y: frame.maxY - r[1] - r[3], width: r[2], height: r[3])
            view.maskImage = roundedMask(min(r[4], r[2] / 2, r[3] / 2).rounded())
            view.isHidden = false
        }
    }

    /// The page reports panels in its own coordinates, so they move with the window.
    func windowDidResize(_ notification: Notification) {
        DispatchQueue.main.async { self.showPanels(self.lastPanels) }
    }

    func roundedMask(_ radius: CGFloat) -> NSImage? {
        guard radius >= 1 else { return nil }
        if let made = maskCache[radius] { return made }
        let side = radius * 2 + 1
        let image = NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        maskCache[radius] = image
        return image
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard message.webView === webView, message.frameInfo.isMainFrame, let body = message.body as? [String: Any]
        else { return }
        // Development runs can flip zen from the page, to trace what a switch looks like.
        if debugLog, body["debug"] as? String == "toggleZen" { return toggleZen() }
        if let name = body["cursor"] as? String {
            wantedCursor = cursor(named: name)
            dlog("cursor wanted:", name)
            return applyCursor()
        }
        if let panels = body["panels"] as? [[Any]] {
            lastPanels = panels.map { $0.compactMap { ($0 as? NSNumber)?.doubleValue } }
            return showPanels(lastPanels)
        }
        guard let px = body["sidebar"] as? Double else { return }
        sidebarWidth = CGFloat(max(0, min(px, 420)))
        applySidebar()
        let open = body["open"] as? Bool ?? sidebarOpen
        let kept = body["header"] as? Bool ?? headerKept
        if open != sidebarOpen || kept != headerKept {
            sidebarOpen = open
            headerKept = kept
            applyZenLayout()
        }
    }
}
