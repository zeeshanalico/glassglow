import Cocoa
import WebKit
import ServiceManagement
import Carbon.HIToolbox

// Window-server calls that set how strongly a see-through window blurs what is
// behind it. AppKit has no public control for the blur amount; terminal apps
// use these same calls for their adjustable background blur.
@_silgen_name("CGSMainConnectionID")
func CGSMainConnectionID() -> Int32
@_silgen_name("CGSSetWindowBackgroundBlurRadius")
func CGSSetWindowBackgroundBlurRadius(_ connection: Int32, _ window: Int, _ radius: Int) -> Int32

let appName = "Glassglow"
let debugLog = ProcessInfo.processInfo.environment["GLASS_DEBUG_LOG"] != nil
func dlog(_ items: Any...) {
    guard debugLog else { return }
    print("GLASS_LOG", items.map { "\($0)" }.joined(separator: " "))
    fflush(stdout)
}
func short(_ url: URL?) -> String {
    guard let url = url else { return "nil" }
    return (url.scheme ?? "") + "://" + (url.host ?? "") + url.path
}
let chatGPTHome = URL(string: "https://chatgpt.com/")!
/// Google Search's AI Mode (udm=50 is the AI Mode tab).
let googleAIHome = URL(string: "https://www.google.com/search?udm=50")!
/// The assistant the window shows; chosen with the switch in the title bar.
var usingGoogle: Bool { UserDefaults.standard.string(forKey: "provider") == "google" }
var homeURL: URL { usingGoogle ? googleAIHome : chatGPTHome }

/// Pages that are shown as glass: ChatGPT, and Google's search pages (AI Mode).
/// Sign-in pages and Google's "unusual traffic" check stay solid and readable.
func isGlassPage(_ url: URL?) -> Bool {
    guard let host = url?.host?.lowercased() else { return false }
    if host == "chatgpt.com" || host.hasSuffix(".chatgpt.com") { return true }
    if host == "www.google.com" || host == "google.com" { return !(url?.path.hasPrefix("/sorry") ?? false) }
    return false
}

/// Hosts that stay inside the window when a link or popup points at them.
/// Everything else opens in the default browser.
let inAppHostSuffixes = [
    "chatgpt.com", "openai.com", "oaistatic.com", "oaiusercontent.com", "auth0.com",
    "accounts.google.com", "www.google.com", "ogs.google.com", "appleid.apple.com", "login.microsoftonline.com", "login.live.com",
]

func staysInApp(_ url: URL?) -> Bool {
    guard let url = url, let host = url.host?.lowercased() else { return true }
    if url.scheme != "https" && url.scheme != "http" { return true }
    return inAppHostSuffixes.contains { host == $0 || host.hasSuffix("." + $0) }
}

/// The status text. It shows and hides its pill by itself, and keeps to
/// colours that read on the pill's dark background.
final class StatusField: NSTextField {
    override var stringValue: String {
        didSet { superview?.isHidden = stringValue.isEmpty }
    }
    override var textColor: NSColor? {
        get { super.textColor }
        set { super.textColor = newValue == .systemRed ? NSColor(red: 1, green: 0.5, blue: 0.47, alpha: 1) : .white }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate,
    WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate, WKScriptMessageHandler
{
    var window: NSWindow!
    var webView: WKWebView!
    var hotKeyRef: EventHotKeyRef?
    var downloadTargets: [ObjectIdentifier: URL] = [:]
    var popups: [NSWindow] = []
    var loadingObservation: NSKeyValueObservation?

    let listener = Listener()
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
    let textModeNames = ["ChatGPT's Own Colours", "White", "Black", "White with Dark Outline"]
    /// Which colour the page's text is forced to (an index into textModes).
    var textMode: Int {
        get { min(max(defaults.integer(forKey: "textMode"), 0), 3) }
        set { defaults.set(newValue, forKey: "textMode") }
    }
    var onChatGPT = true // false while the main view shows another site (a sign-in page)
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
        buildWindow()
        buildMenu()
        setUpListener()
        watchCursor()
        registerHotKey()
        let start = ProcessInfo.processInfo.environment["GLASS_DEBUG_URL"].flatMap(URL.init(string:)) ?? homeURL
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
        textButton = titleButton("textformat", "Text colour", #selector(cycleTextMode))
        providerButton = titleButton("arrow.left.arrow.right", "Switch between ChatGPT and Google AI Mode", #selector(switchProvider))
        let stack = NSStackView(views: [spinner, providerButton, sidebarButton, lookButton, textButton, zenButton, recordButton])
        stack.orientation = .horizontal
        stack.spacing = 4
        stack.alignment = .centerY
        stack.translatesAutoresizingMaskIntoConstraints = false
        // A title-bar accessory needs a fixed-size view to lay out in.
        let holder = NSView(frame: NSRect(x: 0, y: 0, width: 208, height: 28))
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
        if ProcessInfo.processInfo.environment["GLASS_DEBUG_CORNER"] != nil {
            // A test copy: keep it out of the way and leave the saved frame alone.
            window.setFrame(NSRect(x: 30, y: 120, width: 330, height: 400), display: false)
        } else {
            window.setFrameAutosaveName("GlassChatMainWindow")
        }
        // The window is rebuilt on every launch, so macOS has nothing to restore
        // (and should not ask about reopening windows after a crash).
        window.isRestorable = false
    }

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

    func titleButton(_ symbol: String, _ help: String, _ action: Selector) -> NSButton {
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: help) ?? NSImage()
        let button = NSButton(image: image, target: self, action: action)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        button.contentTintColor = .secondaryLabelColor
        button.toolTip = help
        button.setAccessibilityLabel(help)
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(equalToConstant: 24).isActive = true
        button.heightAnchor.constraint(equalToConstant: 22).isActive = true
        return button
    }

    func setSymbol(_ button: NSButton, _ symbol: String, tint: NSColor) {
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: button.toolTip)
        button.contentTintColor = tint
    }

    /// The title-bar button steps through the choices; the View menu picks one directly.
    @objc func cycleTextMode() { setTextMode((textMode + 1) % textModes.count) }
    @objc func chooseTextMode(_ sender: NSMenuItem) { setTextMode(sender.tag) }
    func setTextMode(_ mode: Int) {
        textMode = mode
        webView.evaluateJavaScript("window.__glass && window.__glass.setText('\(textModes[textMode])')")
        installGlassScript(into: webView.configuration.userContentController)
        refreshButtons()
        // Say which one is on, since the change itself can be subtle.
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "Text: " + textModeNames[textMode]
        let shown = statusLabel.stringValue
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            if self?.statusLabel.stringValue == shown { self?.statusLabel.stringValue = "" }
        }
    }

    func refreshButtons() {
        let mode = textMode
        textButton.toolTip = "Text colour: " + textModeNames[mode] + " (click to change)"
        textButton.contentTintColor = [NSColor.secondaryLabelColor, .white, .black, .controlAccentColor][mode]
        for item in textItems { item.state = item.tag == mode ? .on : .off }
        setSymbol(zenButton, zen ? "leaf.fill" : "leaf", tint: zen ? .controlAccentColor : .secondaryLabelColor)
        let recording = listener.state == .recording
        let processing = listener.state == .processing
        setSymbol(recordButton, recording ? "stop.circle.fill" : processing ? "xmark.circle" : "record.circle",
                  tint: recording ? .systemRed : .secondaryLabelColor)
    }

    /// Zen with the sidebar closed: the page runs up under the title bar.
    // The page keeps its full height while the sidebar is open (the sidebar
    // gets top padding instead), so opening it does not make the page jump.
    var fullZen: Bool { zen && onChatGPT && !headerKept }
    var onGoogle = false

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
        webView.evaluateJavaScript("window.__glass && window.__glass.setTopInset(\(Int(topInset)))")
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
        if ProcessInfo.processInfo.environment["GLASS_DEBUG_SNAPSHOT"] != nil {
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
        guard debugLog else { return }
        var last = ""
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self = self, let window = self.window else { return }
            let point = window.mouseLocationOutsideOfEventStream
            guard let content = window.contentView, content.frame.contains(point) else { return }
            let hit = content.hitTest(point)
            func name(_ c: NSCursor?) -> String {
                guard let c = c else { return "nil" }
                return c === NSCursor.pointingHand ? "hand" : c === NSCursor.arrow ? "arrow" : c === NSCursor.iBeam ? "ibeam" : "other"
            }
            let over = NSWindow.windowNumber(at: NSEvent.mouseLocation, belowWindowWithWindowNumber: 0)
            let line = "now=\(name(NSCursor.current)) system=\(name(NSCursor.currentSystem)) wanted=\(name(self.wantedCursor)) key=\(window.isKeyWindow) active=\(NSApp.isActive) hit=\(hit.map { String(describing: type(of: $0)) } ?? "nil") topWindowIsOurs=\(over == window.windowNumber)"
            if line != last { last = line; dlog("cursor state:", line) }
        }
    }

    /// Adds or removes the app from the Mac's login items (System Settings ›
    /// General › Login Items shows the same switch).
    @objc func toggleOpenAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            statusLabel.stringValue = "Could not change Open at Login: \(error.localizedDescription)"
        }
        defaults.set(service.status == .enabled, forKey: "openAtLogin")
        loginItem?.state = service.status == .enabled ? .on : .off
        dlog("login item status:", service.status.rawValue)
    }

    /// Flips between ChatGPT and Google's AI Mode and opens the chosen one.
    @objc func switchProvider() {
        defaults.set(usingGoogle ? "chatgpt" : "google", forKey: "provider")
        providerItem?.title = usingGoogle ? "Switch to ChatGPT" : "Switch to Google AI Mode"
        providerButton?.toolTip = usingGoogle ? "Showing Google AI Mode. Click for ChatGPT" : "Showing ChatGPT. Click for Google AI Mode"
        statusLabel.stringValue = usingGoogle ? "Google AI Mode" : "ChatGPT"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if ["Google AI Mode", "ChatGPT"].contains(self.statusLabel.stringValue) { self.statusLabel.stringValue = "" }
        }
        webView.load(URLRequest(url: homeURL))
    }

    @objc func copyDiagnostics() {
        webView.evaluateJavaScript("window.__glass ? window.__glass.stats() : 'no glass script'") { result, error in
            let page = (result as? String) ?? String(describing: error ?? "nil" as Any)
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
            let text = "Glassglow \(version) zen=\(self.zen) fullZen=\(self.fullZen) sidebarOpen=\(self.sidebarOpen) headerKept=\(self.headerKept) style=\(self.glassStyle)\n\(page)"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            self.statusLabel.stringValue = "Diagnostics copied; paste them to whoever is helping"
        }
    }

    // MARK: Panels

    /// Draws a light, fixed blur behind each panel the page reports (sidebar,
    /// input box, menus), independent of the sliders that shape the main area.
    /// Rectangles are [x, y, width, height, corner radius] in page pixels.
    func showPanels(_ rects: [[Double]]) {
        let zoom = webView.pageZoom
        let frame = webView.frame
        while panelViews.count < rects.count {
            let view = NSVisualEffectView()
            view.material = .hudWindow
            view.blendingMode = .behindWindow
            view.state = .active
            view.alphaValue = 0.35 // a light touch: enough blur to read over, little tint
            panelHost.addSubview(view)
            panelViews.append(view)
        }
        for (index, view) in panelViews.enumerated() {
            guard index < rects.count, rects[index].count >= 5 else { view.isHidden = true; continue }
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

    // MARK: Menu

    func buildMenu() {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        app.addItem(.separator())
        loginItem = app.addItem(withTitle: "Open at Login", action: #selector(toggleOpenAtLogin), keyEquivalent: "")
        // Installing an update can drop the login item; put it back if it was wanted.
        if defaults.bool(forKey: "openAtLogin"), SMAppService.mainApp.status != .enabled {
            try? SMAppService.mainApp.register()
        }
        loginItem?.state = SMAppService.mainApp.status == .enabled ? .on : .off
        dlog("login item status at launch:", SMAppService.mainApp.status.rawValue)
        app.addItem(.separator())
        app.addItem(withTitle: "Hide \(appName)", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        let others = app.addItem(withTitle: "Hide Others", action: #selector(NSApplication.hideOtherApplications(_:)), keyEquivalent: "h")
        others.keyEquivalentModifierMask = [.command, .option]
        app.addItem(.separator())
        app.addItem(withTitle: "Quit \(appName)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        main.addItem(submenu(app, title: appName))

        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        let redo = edit.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        main.addItem(submenu(edit, title: "Edit"))

        let view = NSMenu(title: "View")
        let label = view.addItem(withTitle: "Background Opacity", action: nil, keyEquivalent: "")
        label.isEnabled = false
        view.addItem(sliderItem(value: glassPercent, max: 100, action: #selector(opacityChanged(_:))))
        let blurLabel = view.addItem(withTitle: "Blur", action: nil, keyEquivalent: "")
        blurLabel.isEnabled = false
        view.addItem(sliderItem(value: blurRadius, max: 60, action: #selector(blurChanged(_:))))
        let styleMenu = NSMenu(title: "Glass Style")
        for (i, name) in ["Frosted (fixed)", "Liquid Glass", "Clear Liquid Glass", "Adjustable Blur"].enumerated() {
            let item = styleMenu.addItem(withTitle: name, action: #selector(chooseStyle(_:)), keyEquivalent: "")
            item.tag = i
            item.state = i == glassStyle ? .on : .off
            styleItems.append(item)
        }
        view.addItem(submenu(styleMenu, title: "Glass Style"))
        view.addItem(.separator())
        sidebarItem = view.addItem(withTitle: "Show or Hide Sidebar", action: #selector(toggleSidebar), keyEquivalent: "s")
        sidebarItem.keyEquivalentModifierMask = [.command, .shift]
        let textMenu = NSMenu()
        for (index, name) in textModeNames.enumerated() {
            let item = textMenu.addItem(withTitle: name, action: #selector(chooseTextMode(_:)), keyEquivalent: "")
            item.tag = index
            textItems.append(item)
        }
        let textParent = view.addItem(withTitle: "Text Colour", action: nil, keyEquivalent: "")
        textParent.submenu = textMenu
        providerItem = view.addItem(withTitle: usingGoogle ? "Switch to ChatGPT" : "Switch to Google AI Mode", action: #selector(switchProvider), keyEquivalent: "g")
        providerItem?.keyEquivalentModifierMask = [.command, .shift]
        zenItem = view.addItem(withTitle: "Zen Mode", action: #selector(toggleZen), keyEquivalent: "z")
        zenItem.keyEquivalentModifierMask = [.command, .control]
        zenItem.state = zen ? .on : .off
        applySidebar()
        view.addItem(.separator())
        view.addItem(withTitle: "New Chat", action: #selector(newChat), keyEquivalent: "n")
        view.addItem(withTitle: "Reload", action: #selector(reloadPage), keyEquivalent: "r")
        view.addItem(withTitle: "Copy Diagnostics", action: #selector(copyDiagnostics), keyEquivalent: "")
        view.addItem(withTitle: "Back", action: #selector(goBack), keyEquivalent: "[")
        view.addItem(withTitle: "Forward", action: #selector(goForward), keyEquivalent: "]")
        view.addItem(.separator())
        view.addItem(withTitle: "Text Size 100%", action: #selector(zoomReset), keyEquivalent: "0")
        view.addItem(withTitle: "Larger Text", action: #selector(zoomIn), keyEquivalent: "+")
        view.addItem(withTitle: "Smaller Text", action: #selector(zoomOut), keyEquivalent: "-")
        main.addItem(submenu(view, title: "View"))

        let listen = NSMenu(title: "Listen")
        listenItem = listen.addItem(withTitle: "Start Recording", action: #selector(toggleListening), keyEquivalent: "r")
        listenItem.keyEquivalentModifierMask = [.control, .option]
        let discard = listen.addItem(withTitle: "Discard Recording", action: #selector(cancelListening), keyEquivalent: "\u{8}")
        discard.keyEquivalentModifierMask = [.control, .option]
        listen.addItem(.separator())
        autoListenItem = listen.addItem(withTitle: "Record Automatically When Sound Plays", action: #selector(toggleAutoListen), keyEquivalent: "")
        voiceStopItem = listen.addItem(withTitle: "Stop When I Speak", action: #selector(toggleVoiceStop), keyEquivalent: "")
        autoSendItem = listen.addItem(withTitle: "Send to ChatGPT Automatically", action: #selector(toggleAutoSend), keyEquivalent: "")
        main.addItem(submenu(listen, title: "Listen"))

        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(.separator())
        let toggle = win.addItem(withTitle: "Show or Hide \(appName)", action: #selector(toggleWindow), keyEquivalent: " ")
        toggle.keyEquivalentModifierMask = [.control, .option]
        main.addItem(submenu(win, title: "Window"))
        NSApp.windowsMenu = win

        NSApp.mainMenu = main
    }

    func submenu(_ menu: NSMenu, title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    func sliderItem(value: Double, max: Double, action: Selector) -> NSMenuItem {
        let slider = NSSlider(value: value, minValue: 0, maxValue: max, target: self, action: action)
        slider.isContinuous = true
        slider.frame = NSRect(x: 20, y: 4, width: 190, height: 24)
        menuSliders[action] = slider
        let box = NSView(frame: NSRect(x: 0, y: 0, width: 230, height: 32))
        box.addSubview(slider)
        let item = NSMenuItem()
        item.view = box
        return item
    }

    // MARK: Actions

    @objc func opacityChanged(_ sender: NSSlider) {
        glassPercent = sender.doubleValue.rounded()
        if let other = menuSliders[#selector(opacityChanged(_:))], other !== sender { other.doubleValue = glassPercent }
        webView.evaluateJavaScript("window.__glass && window.__glass.setAlpha(\(Int(glassPercent)))")
        installGlassScript(into: webView.configuration.userContentController)
    }

    // MARK: Listening

    func setUpListener() {
        listener.stopOnVoice = stopOnVoice
        listener.onStatus = { [weak self] text, recording in
            guard let self = self else { return }
            self.statusLabel.stringValue = recording ? "● " + text : text
            self.statusLabel.textColor = recording ? .systemRed : .secondaryLabelColor
            self.listenItem.title = self.listener.state == .recording ? "Stop and Add to Chat"
                : self.listener.state == .processing ? "Cancel Transcription" : "Start Recording"
            self.refreshButtons()
        }
        listener.onResult = { [weak self] text, typedLive in
            guard let self = self else { return }
            if typedLive { self.showLive(text, session: self.liveSessionShown, final: true) } else { self.addToChat(text) }
        }
        listener.onLive = { [weak self] text, session in self?.showLive(text, session: session, final: false) }
        listener.isOwnSoundPlaying = { [weak self] in
            // WebKit's own flag for "this page is making sound".
            guard let web = self?.webView, web.responds(to: Selector(("_isPlayingAudio"))) else { return false }
            return (web.value(forKey: "_isPlayingAudio") as? Bool) ?? false
        }
        refreshListenMenu()
        listener.onAutoListenFailed = { [weak self] in
            self?.autoListen = false
            self?.refreshListenMenu()
        }
        if autoListen { listener.setAutoListen(true) }
    }

    func refreshListenMenu() {
        autoListenItem.state = autoListen ? .on : .off
        voiceStopItem.state = stopOnVoice ? .on : .off
        autoSendItem.state = autoSend ? .on : .off
    }

    @objc func toggleListening() { listener.toggle() }
    @objc func cancelListening() { listener.cancel() }

    @objc func toggleAutoListen() {
        autoListen.toggle()
        // If the Mac's sound can't be tapped, the setting goes back off.
        listener.setAutoListen(autoListen)
        refreshListenMenu()
    }

    @objc func toggleVoiceStop() {
        stopOnVoice.toggle()
        listener.stopOnVoice = stopOnVoice
        refreshListenMenu()
    }

    @objc func toggleAutoSend() {
        autoSend.toggle()
        refreshListenMenu()
    }

    // Live transcription: the words heard so far are kept up to date in the
    // input box. Only one update runs at a time; newer text replaces a waiting one.
    var liveSessionShown = 0
    var liveBusy = false
    var liveWaiting: (String, Int, Bool)?

    func showLive(_ text: String, session: Int, final: Bool) {
        liveSessionShown = session
        if liveBusy {
            // Never let a later partial update displace the final one.
            if liveWaiting?.2 != true || final { liveWaiting = (text, session, final) }
            return
        }
        liveBusy = true
        let script = """
            if (!/(^|\\.)chatgpt\\.com$|^(www\\.)?google\\.com$/.test(location.hostname)) return 'no-input';
            const el = document.querySelector('#prompt-textarea')
              || document.querySelector('form [contenteditable="true"]')
              || document.querySelector('form textarea')
              || [...document.querySelectorAll('textarea')].find((t) => t.offsetWidth > 0);
            if (!el) return 'no-input';
            const read = () => (el.isContentEditable ? el.innerText : el.value).replace(/\\u00a0/g, ' ').replace(/\\n+$/, '');
            let cur = read();
            let st = window.__glassLive;
            // What was in the box before this recording stays in front of the new text.
            if (!st || st.session !== session) st = window.__glassLive = { session, base: cur };
            if (!cur.startsWith(st.base)) return 'edited';
            const want = st.base + (st.base && text ? ' ' : '') + text;
            if (cur !== want) {
              el.focus();
              if (el.isContentEditable) {
                const sel = getSelection(); sel.selectAllChildren(el); sel.collapseToEnd();
              } else {
                el.setSelectionRange(el.value.length, el.value.length);
              }
              let same = 0;
              while (same < cur.length && same < want.length && cur[same] === want[same]) same++;
              // Take back only the part that changed, then type the rest.
              // ...as one selection and one edit, not a keystroke per character.
              const extra = Math.min(cur.length - same, 20000);
              if (extra > 0) {
                if (el.isContentEditable) {
                  const sel = getSelection();
                  for (let i = 0; i < extra; i++) sel.modify('extend', 'backward', 'character');
                } else {
                  el.setSelectionRange(el.value.length - extra, el.value.length);
                }
                document.execCommand('delete');
              }
              cur = read();
              same = 0;
              while (same < cur.length && same < want.length && cur[same] === want[same]) same++;
              if (want.length > same) document.execCommand('insertText', false, want.slice(same));
            }
            if (!final) return 'typed';
            window.__glassLive = null;
            if (!send || !text) return 'inserted';
            await new Promise((r) => setTimeout(r, 500));
            const button = document.querySelector(
              '[data-testid="send-button"], #composer-submit-button, button[aria-label="Send prompt"], button[aria-label="Send"]');
            if (button && !button.disabled) { button.click(); return 'sent'; }
            return 'inserted';
            """
        webView.callAsyncJavaScript(
            script, arguments: ["text": text, "session": session, "final": final, "send": autoSend],
            in: nil, in: .page) { result in
            var outcome = "failed"
            if case .success(let value) = result, let value = value as? String { outcome = value }
            if final || outcome != "typed" { dlog("live:", outcome, final ? "final" : "") }
            if final, !text.isEmpty, outcome == "no-input" || outcome == "failed" || outcome == "edited" {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self.statusLabel.stringValue = "Copied to the clipboard; paste it with Cmd+V"
            }
            // A short pause keeps the typing smooth instead of frantic.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                self.liveBusy = false
                if let next = self.liveWaiting {
                    self.liveWaiting = nil
                    self.showLive(next.0, session: next.1, final: next.2)
                }
            }
        }
    }

    /// Types text into ChatGPT's input box, and optionally presses send.
    /// If the box can't be found the text goes to the clipboard instead.
    func addToChat(_ text: String, done: ((String) -> Void)? = nil) {
        let script = """
            // Only ever type into ChatGPT, never into whatever other page is showing.
            if (!/(^|\\.)chatgpt\\.com$|^(www\\.)?google\\.com$/.test(location.hostname)) return 'no-input';
            const el = document.querySelector('#prompt-textarea')
              || document.querySelector('form [contenteditable="true"]')
              || document.querySelector('form textarea')
              || [...document.querySelectorAll('textarea')].find((t) => t.offsetWidth > 0);
            if (!el) return 'no-input';
            el.focus();
            if (el.isContentEditable) {
              const sel = getSelection(); sel.selectAllChildren(el); sel.collapseToEnd();
            } else {
              el.setSelectionRange(el.value.length, el.value.length);
            }
            const existing = el.isContentEditable ? el.innerText.trim() : el.value.trim();
            if (!document.execCommand('insertText', false, (existing ? ' ' : '') + text)) return 'failed';
            if (!send) return 'inserted';
            await new Promise((r) => setTimeout(r, 500));
            const button = document.querySelector(
              '[data-testid="send-button"], #composer-submit-button, button[aria-label="Send prompt"], button[aria-label="Send"]');
            if (button && !button.disabled) { button.click(); return 'sent'; }
            return 'inserted';
            """
        webView.callAsyncJavaScript(script, arguments: ["text": text, "send": autoSend], in: nil, in: .page) { result in
            var outcome = "failed"
            if case .success(let value) = result, let value = value as? String { outcome = value }
            if outcome == "failed" || outcome == "no-input" {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(text, forType: .string)
                self.statusLabel.stringValue = "Copied to the clipboard; paste it with Cmd+V"
            }
            dlog("addToChat:", outcome)
            done?(outcome)
        }
    }

    /// Checks used while developing; they run only when asked for by environment variable.
    func runListenTests() {
        let env = ProcessInfo.processInfo.environment
        if let next = env["GLASS_DEBUG_THEN_URL"].flatMap(URL.init(string:)), !wentToSecondURL {
            // Go on to a second page first, to check moving between sites.
            wentToSecondURL = true
            webView.load(URLRequest(url: next))
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.runListenTests() }
            return
        }
        if let js = env["GLASS_DEBUG_EVAL"] {
            // A function body: it may await, so a check can wait for the page to settle.
            webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .success(let value): dlog("eval:", value)
                case .failure(let error): dlog("eval:", error)
                }
            }
        }
        if let path = env["GLASS_TEST_AUDIO"] {
            let url = URL(fileURLWithPath: path)
            let report: (String?, String?) -> Void = { text, problem in
                dlog("recognised:", text ?? "nil", "| problem:", problem ?? "none")
                guard let text = text else { return }
                self.addToChat(text) { _ in
                    self.webView.evaluateJavaScript(
                        "(() => { const e = document.querySelector('#prompt-textarea') || document.querySelector('textarea'); return e ? (e.isContentEditable ? e.innerText : e.value) : 'none'; })()"
                    ) { value, _ in dlog("input now holds:", value ?? "nil") }
                }
            }
            Recognizer.transcribe(url, done: report)
        }
        if env["GLASS_TEST_INSERT"] != nil {
            addToChat("glass chat insert test") { _ in
                self.webView.evaluateJavaScript(
                    "(() => { const e = document.querySelector('#prompt-textarea') || document.querySelector('textarea'); return e ? (e.isContentEditable ? e.innerText : e.value) : 'none'; })()"
                ) { value, _ in dlog("input now holds:", value ?? "nil") }
            }
        }
        if env["GLASS_TEST_TAP"] != nil {
            let tap = SystemAudioTap()
            let queue = DispatchQueue(label: "glass.test")
            var count = 0
            var peak: Float = 0
            do {
                try tap.start(on: queue) { buffer in count += 1; peak = max(peak, rmsLevel(buffer)) }
                dlog("tap started, format:", tap.format as Any)
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                    tap.stop()
                    queue.sync { dlog("tap buffers:", count, "peak level:", peak) }
                }
            } catch { dlog("tap error:", error) }
        }
    }

    @objc func blurChanged(_ sender: NSSlider) {
        blurRadius = sender.doubleValue.rounded()
        if let other = menuSliders[#selector(blurChanged(_:))], other !== sender { other.doubleValue = blurRadius }
        if glassStyle == 3, backdrop == nil {
            // Already the adjustable style: only the radius moves while dragging.
            CGSSetWindowBackgroundBlurRadius(CGSMainConnectionID(), window.windowNumber, Int(blurRadius))
            return
        }
        glassStyle = 3
        applyGlassStyle()
    }

    @objc func chooseStyle(_ sender: NSMenuItem) {
        glassStyle = sender.tag
        applyGlassStyle()
    }

    @objc func toggleSidebar() {
        webView.evaluateJavaScript("window.__glass ? window.__glass.toggleSidebar() : true") { result, _ in
            self.sidebarHidden = (result as? Bool) ?? true
            self.applySidebar()
            self.installGlassScript(into: self.webView.configuration.userContentController)
        }
    }

    @objc func toggleZen() {
        zen.toggle()
        zenItem.state = zen ? .on : .off
        applyZenLayout()
        refreshButtons()
        webView.evaluateJavaScript("window.__glass && window.__glass.setZen(\(zen))")
        installGlassScript(into: webView.configuration.userContentController)
    }

    @objc func newChat() { webView.load(URLRequest(url: homeURL)) }
    @objc func reloadPage() { webView.reload() }
    @objc func goBack() { webView.goBack() }
    @objc func goForward() { webView.goForward() }
    func setZoom(_ value: CGFloat) {
        let zoom = (min(max(value, 0.4), 3) * 100).rounded() / 100
        defaults.set(Double(zoom), forKey: "textZoom")
        webView.pageZoom = zoom
        applyZenLayout()
        installGlassScript(into: webView.configuration.userContentController)
        applySidebar()
    }
    @objc func zoomReset() { setZoom(1) }
    @objc func zoomIn() { setZoom(webView.pageZoom + 0.1) }
    @objc func zoomOut() { setZoom(webView.pageZoom - 0.1) }

    @objc func toggleWindow() {
        if NSApp.isActive && window.isVisible && window.isKeyWindow {
            NSApp.hide(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        }
    }

    // MARK: Global hotkey (Control+Option+Space)

    func registerHotKey() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var key = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                              nil, MemoryLayout<EventHotKeyID>.size, nil, &key)
            let which = key.id
            DispatchQueue.main.async {
                guard let app = NSApp.delegate as? AppDelegate else { return }
                if which == 2 { app.toggleListening() } else { app.toggleWindow() }
            }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x474C_4153), id: 1)
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), id,
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr { NSLog("Glassglow: could not register the global hotkey (%d)", status) }
        // Control+Option+R starts and stops a recording from any app.
        var recordRef: EventHotKeyRef?
        let recordID = EventHotKeyID(signature: OSType(0x474C_4153), id: 2)
        RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), recordID,
                            GetApplicationEventTarget(), 0, &recordRef)
    }

    // MARK: Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        dlog("action", action.navigationType.rawValue, "main:", action.targetFrame?.isMainFrame as Any,
             "download:", action.shouldPerformDownload, short(action.request.url))
        if action.shouldPerformDownload { return decisionHandler(.download) }
        if action.navigationType == .linkActivated, action.targetFrame?.isMainFrame != false,
           !staysInApp(action.request.url), let url = action.request.url {
            NSWorkspace.shared.open(url)
            return decisionHandler(.cancel)
        }
        decisionHandler(.allow)
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        dlog("response", (response.response as? HTTPURLResponse)?.statusCode as Any, response.response.mimeType as Any,
             "canShow:", response.canShowMIMEType, "main:", response.isForMainFrame, short(response.response.url))
        decisionHandler(response.canShowMIMEType ? .allow : .download)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        dlog("popup request", action.navigationType.rawValue, short(action.request.url))
        // Ordinary links to other sites go to the default browser.
        if action.navigationType == .linkActivated, let url = action.request.url,
           url.scheme == "https" || url.scheme == "http", !staysInApp(url) {
            NSWorkspace.shared.open(url)
            return nil
        }
        // Everything else (sign-in popups above all) gets a real, solid window
        // that the page can talk to and close when it is done.
        let popup = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 700),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        popup.title = appName
        popup.isReleasedWhenClosed = false
        let child = WKWebView(frame: popup.contentLayoutRect, configuration: configuration)
        child.navigationDelegate = self
        child.uiDelegate = self
        child.autoresizingMask = [.width, .height]
        popup.contentView = child
        popup.center()
        popup.makeKeyAndOrderFront(nil)
        popups.append(popup)
        // Closing it with the red button must let go of the page as well.
        var token: NSObjectProtocol?
        token = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: popup, queue: .main) { [weak self, weak popup] _ in
            if let token = token { NotificationCenter.default.removeObserver(token) }
            guard let self = self, let popup = popup else { return }
            self.popups.removeAll { $0 === popup }
            DispatchQueue.main.async { popup.contentView = nil }
        }
        return child
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        dlog("didFail", error.localizedDescription)
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let code = (error as NSError).code
        dlog("didFailProvisional", code, error.localizedDescription)
        // -999 is a cancelled load and 102 a download taking over; neither is a failure.
        guard webView === self.webView, code != NSURLErrorCancelled, code != 102 else { return }
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "Can't reach ChatGPT. Trying again…"
        let failed = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self = self, !self.webView.isLoading, self.webView.url == nil || self.webView.url == failed else { return }
            self.statusLabel.stringValue = ""
            self.webView.load(URLRequest(url: failed ?? homeURL))
        }
    }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        dlog("web process terminated")
        // Otherwise the window stays empty until the app is restarted.
        if webView === self.webView { webView.reload() }
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let popup = webView.window, popup !== window else { return }
        popup.close()
        popups.removeAll { $0 === popup }
    }

    /// Glass only suits ChatGPT's own pages. Anything else (sign-in pages
    /// especially) gets a normal solid page so its text stays readable.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        dlog("commit", short(webView.url))
        guard webView === self.webView else { return }
        let glassy = isGlassPage(webView.url)
        let host = webView.url?.host?.lowercased() ?? ""
        let google = glassy && host.hasSuffix("google.com")
        // Google follows the system's light or dark setting; dark suits glass.
        webView.appearance = google ? NSAppearance(named: .darkAqua) : nil
        if google != onGoogle { onGoogle = google; applyZenLayout() }
        webView.setValue(!glassy, forKey: "drawsBackground")
        if debugLog { DispatchQueue.main.asyncAfter(deadline: .now() + 8) { self.debugAfterLoad() } }
        // A new page starts with its sidebar closed and reports afresh.
        let stale = sidebarOpen || headerKept
        sidebarOpen = false
        headerKept = false
        wantedCursor = nil
        if glassy != onChatGPT || stale {
            onChatGPT = glassy
            applyZenLayout()
        }
        if !glassy {
            lastPanels = []
            showPanels([])
            sidebarWidth = 0
            applySidebar()
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard webView === self.webView else { return }
        debugAfterLoad()
    }

    /// Development checks. They run once: when the page finishes loading, or a
    /// while after it starts for pages that never report being finished.
    func debugAfterLoad() {
        guard let webView = webView, !ranDebugAfterLoad else { return }
        ranDebugAfterLoad = true
        if !ranListenTests, debugLog {
            ranListenTests = true
            Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
                webView.evaluateJavaScript("window.__glass ? (window.__glass.rescan(), window.__glass.stats()) : 'no glass script'") { result, error in
                    dlog("stats", result ?? error ?? "nil")
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { self.runListenTests() }
        }
        guard let path = ProcessInfo.processInfo.environment["GLASS_DEBUG_SNAPSHOT"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(ProcessInfo.processInfo.environment["GLASS_DEBUG_SNAPSHOT_DELAY"] ?? "") ?? 5)) {
            webView.evaluateJavaScript("window.__glass ? window.__glass.stats() : 'no glass script'") { result, error in
                print("GLASS_STATS", result ?? error ?? "nil", "URL", webView.url?.host ?? "-")
                fflush(stdout)
            }
            webView.takeSnapshot(with: nil) { image, _ in
                guard let tiff = image?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { return }
                try? png.write(to: URL(fileURLWithPath: path))
                print("GLASS_SNAPSHOT", path)
                fflush(stdout)
            }
        }
    }

    // MARK: Downloads

    func webView(_ webView: WKWebView, navigationAction: WKNavigationAction, didBecome download: WKDownload) {
        download.delegate = self
    }

    func webView(_ webView: WKWebView, navigationResponse: WKNavigationResponse, didBecome download: WKDownload) {
        download.delegate = self
    }

    func download(_ download: WKDownload, decideDestinationUsing response: URLResponse,
                  suggestedFilename: String, completionHandler: @escaping (URL?) -> Void) {
        let folder = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        let name = suggestedFilename.isEmpty ? "download" : suggestedFilename
        let base = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var target = folder.appendingPathComponent(name)
        var n = 2
        while FileManager.default.fileExists(atPath: target.path) {
            target = folder.appendingPathComponent(ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
            n += 1
        }
        downloadTargets[ObjectIdentifier(download)] = target
        completionHandler(target)
    }

    func downloadDidFinish(_ download: WKDownload) {
        if let url = downloadTargets.removeValue(forKey: ObjectIdentifier(download)) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    func download(_ download: WKDownload, didFailWithError error: Error, resumeData: Data?) {
        downloadTargets.removeValue(forKey: ObjectIdentifier(download))
        NSLog("Glassglow: download failed: %@", error.localizedDescription)
    }

    // MARK: Page dialogs, file picker, microphone

    func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.beginSheetModal(for: webView.window ?? window) { _ in completionHandler() }
    }

    func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: webView.window ?? window) { completionHandler($0 == .alertFirstButtonReturn) }
    }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo, completionHandler: @escaping ([URL]?) -> Void) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.beginSheetModal(for: webView.window ?? window) { completionHandler($0 == .OK ? panel.urls : nil) }
    }

    func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin,
                 initiatedByFrame frame: WKFrameInfo, type: WKMediaCaptureType,
                 decisionHandler: @escaping (WKPermissionDecision) -> Void) {
        let host = origin.host.lowercased()
        decisionHandler(host == "chatgpt.com" || host.hasSuffix(".chatgpt.com") ? .grant : .prompt)
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
