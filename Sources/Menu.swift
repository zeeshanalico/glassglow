import Cocoa
import WebKit
import ServiceManagement
import Carbon.HIToolbox

// The menu bar, and what its items and the title-bar buttons do.

extension AppDelegate {
    // MARK: Menu

    func buildMenu() {
        let main = NSMenu()

        let app = NSMenu()
        app.addItem(withTitle: "About \(appName)", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        // Shown only when there is something to say.
        updateItem = app.addItem(withTitle: "An Update Is Available…", action: #selector(openDownloadPage), keyEquivalent: "")
        updateItem?.isHidden = true
        healthItem = app.addItem(withTitle: "The Page Has Changed", action: #selector(copyDiagnostics), keyEquivalent: "")
        healthItem?.isHidden = true
        healthItem?.toolTip = "Click to copy diagnostics"
        app.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdatesNow), keyEquivalent: "")
        autoUpdateItem = app.addItem(withTitle: "Check for Updates Automatically", action: #selector(toggleAutoUpdateCheck), keyEquivalent: "")
        autoUpdateItem?.state = checksAutomatically ? .on : .off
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
        providerItem = view.addItem(withTitle: "", action: #selector(switchProvider), keyEquivalent: "g")
        providerItem?.keyEquivalentModifierMask = [.command, .shift]
        refreshProvider()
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
        let dictate = listen.addItem(withTitle: "Dictate, Then Send", action: #selector(dictateAndSend), keyEquivalent: "d")
        dictate.keyEquivalentModifierMask = [.control, .option]
        listen.addItem(.separator())
        let discard = listen.addItem(withTitle: "Discard Recording", action: #selector(cancelListening), keyEquivalent: "\u{8}")
        discard.keyEquivalentModifierMask = [.control, .option]
        listen.addItem(.separator())
        autoListenItem = listen.addItem(withTitle: "Record Automatically When Sound Plays", action: #selector(toggleAutoListen), keyEquivalent: "")
        voiceStopItem = listen.addItem(withTitle: "Stop When I Speak", action: #selector(toggleVoiceStop), keyEquivalent: "")
        autoSendItem = listen.addItem(withTitle: "Send Automatically", action: #selector(toggleAutoSend), keyEquivalent: "")
        main.addItem(submenu(listen, title: "Listen"))

        let assistMenu = NSMenu(title: "Assist")
        assistItem = assistMenu.addItem(withTitle: "Start Live Assist", action: #selector(toggleAssist), keyEquivalent: "a")
        assistItem?.keyEquivalentModifierMask = [.control, .option]
        assistItem?.toolTip = "Listens to the sound your Mac plays, such as the other person on a call, and picks out their questions."
        let answer = assistMenu.addItem(withTitle: "Answer Now", action: #selector(answerNow), keyEquivalent: "\r")
        answer.keyEquivalentModifierMask = [.control, .option]
        answer.toolTip = "Sends the question that was just heard, or whatever has been said so far."
        let screen = assistMenu.addItem(withTitle: "Ask About the Screen", action: #selector(askAboutScreen), keyEquivalent: "s")
        screen.keyEquivalentModifierMask = [.control, .option]
        screen.toolTip = "Sends a picture of your screen, without Glassglow in it, and asks for the answer to what it shows."
        assistMenu.addItem(.separator())
        assistAutoItem = assistMenu.addItem(withTitle: "Answer Questions Automatically", action: #selector(toggleAssistAuto), keyEquivalent: "")
        assistAutoItem?.toolTip = "Sends each finished question from your account without waiting for the shortcut."
        assistWhisperItem = assistMenu.addItem(withTitle: "Transcribe with Whisper", action: #selector(toggleAssistWhisper), keyEquivalent: "")
        assistWhisperItem?.toolTip = "Uses a Whisper model on this Mac (a 190 MB download the first time). Off uses macOS's own speech recognition."
        assistMeItem = assistMenu.addItem(withTitle: "Include What I Say", action: #selector(toggleAssistHearsMe), keyEquivalent: "")
        assistMeItem?.toolTip = "Transcribes your microphone on this Mac and passes what you said along with the next question."
        assistMenu.addItem(.separator())
        let lengthMenu = NSMenu(title: "Answer Length")
        for (tag, name) in assistLengths.enumerated() {
            let item = lengthMenu.addItem(withTitle: name, action: #selector(chooseAssistLength(_:)), keyEquivalent: "")
            item.tag = tag
            assistLengthItems.append(item)
        }
        assistMenu.addItem(submenu(lengthMenu, title: "Answer Length"))
        let answerStyleMenu = NSMenu(title: "Answer Style")
        for (tag, name) in assistStyles.enumerated() {
            let item = answerStyleMenu.addItem(withTitle: name, action: #selector(chooseAssistStyle(_:)), keyEquivalent: "")
            item.tag = tag
            assistStyleItems.append(item)
        }
        assistMenu.addItem(submenu(answerStyleMenu, title: "Answer Style"))
        assistMenu.addItem(withTitle: "Notes for Live Assist…", action: #selector(showAssistNotes), keyEquivalent: "")
        assistMenu.addItem(.separator())
        assistMenu.addItem(withTitle: "Copy Transcript", action: #selector(copyTranscript), keyEquivalent: "")
        assistMenu.addItem(withTitle: "Save Transcript…", action: #selector(saveTranscript), keyEquivalent: "")
        main.addItem(submenu(assistMenu, title: "Assist"))

        let win = NSMenu(title: "Window")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        win.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        win.addItem(.separator())
        let toggle = win.addItem(withTitle: "Show or Hide \(appName)", action: #selector(toggleWindow), keyEquivalent: " ")
        toggle.keyEquivalentModifierMask = [.control, .option]
        win.addItem(.separator())
        privateItem = win.addItem(withTitle: "Hide from Screen Sharing (Best Effort)", action: #selector(togglePrivate), keyEquivalent: "h")
        privateItem?.keyEquivalentModifierMask = [.command, .shift]
        privateItem?.toolTip = "Asks macOS to leave Glassglow out of screenshots, recordings and shares. Some capture tools ignore the request: try it in your meeting app first."
        shareItem = win.addItem(withTitle: "Hide Window While Screen Is Captured", action: #selector(toggleHideWhileShared), keyEquivalent: "")
        shareItem?.toolTip = "Takes the window off screen when a recording or share starts, and puts it back when it ends."
        shareItem?.state = hidesWhileShared ? .on : .off
        applyPrivacy()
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
        page("setAlpha(\(Int(glassPercent)))")
        settingsChanged()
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
            self.settingsChanged()
        }
    }

    @objc func toggleZen() {
        zen.toggle()
        zenItem.state = zen ? .on : .off
        refreshButtons()
        // The page fades out, rearranges unseen, and fades back in.
        zenTurn += 1
        let mine = zenTurn
        fadePage(to: 0, over: 0.09) { [weak self] in
            guard let self = self else { return }
            if self.zenTurn == mine { self.switchZen() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                if self.zenTurn == mine { self.fadePage(to: 1, over: 0.18) }
            }
        }
    }

    func switchZen() {
        // The page and the window around it change in an order that never
        // shows a half-switched state. (The window's part also installs the
        // script with the new setting for the next page.)
        if zen {
            // Into zen: the page hides its top bar and makes room for the title
            // bar first; only then does the page area grow up under it.
            // Otherwise the top bar's icons slide up before they vanish.
            let js = "window.__glass && (window.__glass.setZen(true), window.__glass.setTopInset(\(Int(topInset))))"
            webView.evaluateJavaScript(js) { [weak self] _, _ in
                // One more turn of the run loop, so the page has drawn the change.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                    guard let self = self, self.zen else { return }
                    self.applyZenLayout()
                }
            }
        } else {
            // Out of zen: the page area moves back below the title bar first,
            // then the page brings its top bar back into the space that made.
            applyZenLayout()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self = self, !self.zen else { return }
                self.page("setZen(false)")
            }
        }
    }

    @objc func newChat() { assistPrimed = false; leavePage { self.webView.load(URLRequest(url: homeURL)) } }
    @objc func reloadPage() { webView.reload() }
    @objc func goBack() { webView.goBack() }
    @objc func goForward() { webView.goForward() }
    func setZoom(_ value: CGFloat) {
        let zoom = (min(max(value, 0.4), 3) * 100).rounded() / 100
        defaults.set(Double(zoom), forKey: "textZoom")
        webView.pageZoom = zoom
        applyZenLayout()
        applySidebar()
    }
    @objc func zoomReset() { setZoom(1) }
    @objc func zoomIn() { setZoom(webView.pageZoom + 0.1) }
    @objc func zoomOut() { setZoom(webView.pageZoom - 0.1) }

    /// One shortcut for speaking a prompt: the first press brings the window
    /// forward and starts the page's own dictation; the next press finishes it
    /// and sends what was said.
    @objc func dictateAndSend() {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        webView.callAsyncJavaScript("return window.__glass ? await window.__glass.dictate() : 'no-mic'",
                                    arguments: [:], in: nil, in: .page) { [weak self] result in
            var outcome = "no-mic"
            if case .success(let value) = result, let value = value as? String { outcome = value }
            dlog("dictate:", outcome)
            switch outcome {
            case "started": self?.flash("Dictating. Press Control+Option+D again to send", seconds: 4)
            case "sent": self?.flash("Sent", seconds: 1.5)
            case "typed": self?.flash("Your words are in the box, but the page would not send them", seconds: 4)
            case "empty": self?.flash("Nothing was heard, so nothing was sent", seconds: 3)
            default: self?.flash("No dictate button on this page", seconds: 3)
            }
        }
    }

    @objc func toggleWindow() {
        // The window fades instead of popping in and out.
        windowTurn += 1
        let mine = windowTurn
        if NSApp.isActive && window.isVisible && window.isKeyWindow {
            guard !reduceMotion else { NSApp.hide(nil); return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.11
                window.animator().alphaValue = 0
            }, completionHandler: { [weak self] in
                guard let self = self, self.windowTurn == mine else { return }
                NSApp.hide(nil)
                // Shown again by other means (the Dock), it must not be invisible.
                self.window.alphaValue = 1
            })
        } else {
            let wasHidden = NSApp.isHidden || !window.isVisible
            if wasHidden, !reduceMotion { window.alphaValue = 0 }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = reduceMotion ? 0 : 0.14
                window.animator().alphaValue = 1
            }
        }
    }

    /// Adds or removes the app from the Mac's login items (System Settings ›
    /// General › Login Items shows the same switch).
    @objc func toggleOpenAtLogin() {
        let service = SMAppService.mainApp
        do {
            if service.status == .enabled { try service.unregister() } else { try service.register() }
        } catch {
            flash("Could not change Open at Login: \(error.localizedDescription)", seconds: 6)
        }
        defaults.set(service.status == .enabled, forKey: "openAtLogin")
        loginItem?.state = service.status == .enabled ? .on : .off
        dlog("login item status:", service.status.rawValue)
    }

    /// Whether the window is left out of screenshots, recordings and screen
    /// sharing. You still see it; a viewer sees what is behind it.
    var hiddenFromSharing: Bool {
        environment["GLASS_DEBUG_NOSHARE"] != nil || defaults.bool(forKey: "hideFromSharing")
    }

    @objc func togglePrivate() {
        defaults.set(!defaults.bool(forKey: "hideFromSharing"), forKey: "hideFromSharing")
        applyPrivacy()
        flash(hiddenFromSharing ? "Hidden from screen sharing (best effort: check in your meeting app)" : "Visible in screen sharing", seconds: 3.5)
    }

    func applyPrivacy() {
        privateItem?.state = hiddenFromSharing ? .on : .off
        // Every window of the app: the main one, the look popover, menus' helpers.
        hideWindowsFromSharing = hiddenFromSharing
        for w in NSApp.windows { w.sharingType = hiddenFromSharing ? .none : .readOnly }
        applyTips()
    }

    /// Flips between ChatGPT and Google's AI Mode and opens the chosen one.
    @objc func switchProvider() {
        assistPrimed = false
        defaults.set(usingGoogle ? "chatgpt" : "google", forKey: "provider")
        refreshProvider()
        flash(providerName, seconds: 1.5)
        leavePage { self.webView.load(URLRequest(url: homeURL)) }
    }

    /// The switch's wording follows the assistant that is showing.
    func refreshProvider() {
        providerItem?.title = usingGoogle ? "Switch to ChatGPT" : "Switch to Google"
        setTip(providerButton, usingGoogle ? "Showing Google. Click for ChatGPT" : "Showing ChatGPT. Click for Google")
    }

    @objc func copyDiagnostics() {
        webView.evaluateJavaScript("window.__glass ? window.__glass.stats() : 'no glass script'") { result, error in
            let page = (result as? String) ?? String(describing: error ?? "nil" as Any)
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
            let text = "Glassglow \(version) zen=\(self.zen) fullZen=\(self.fullZen) sidebarOpen=\(self.sidebarOpen) headerKept=\(self.headerKept) style=\(self.glassStyle)\n\(page)"
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            self.flash("Diagnostics copied; paste them to whoever is helping", seconds: 4)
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
                switch which {
                case 2: app.toggleListening()
                case 3: app.dictateAndSend()
                case 4: app.toggleAssist()
                case 5: app.answerNow()
                case 6: app.askAboutScreen()
                default: app.toggleWindow()
                }
            }
            return noErr
        }, 1, &spec, nil, nil)
        let id = EventHotKeyID(signature: OSType(0x474C_4153), id: 1)
        let status = RegisterEventHotKey(UInt32(kVK_Space), UInt32(controlKey | optionKey), id,
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        // Control+Option+R starts and stops a recording from any app.
        var recordRef: EventHotKeyRef?
        let recordID = EventHotKeyID(signature: OSType(0x474C_4153), id: 2)
        let recordStatus = RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), recordID,
                                               GetApplicationEventTarget(), 0, &recordRef)
        // Control+Option+D brings the window forward and starts dictating; again sends.
        var dictateRef: EventHotKeyRef?
        let dictateID = EventHotKeyID(signature: OSType(0x474C_4153), id: 3)
        let dictateStatus = RegisterEventHotKey(UInt32(kVK_ANSI_D), UInt32(controlKey | optionKey), dictateID,
                                                GetApplicationEventTarget(), 0, &dictateRef)
        // A shortcut another app already holds would otherwise just do nothing.
        // Control+Option+A starts and stops Live Assist; Control+Option+Return answers.
        var assistRef: EventHotKeyRef?
        let assistStatus = RegisterEventHotKey(UInt32(kVK_ANSI_A), UInt32(controlKey | optionKey),
                                               EventHotKeyID(signature: OSType(0x474C_4153), id: 4),
                                               GetApplicationEventTarget(), 0, &assistRef)
        var answerRef: EventHotKeyRef?
        let answerStatus = RegisterEventHotKey(UInt32(kVK_Return), UInt32(controlKey | optionKey),
                                               EventHotKeyID(signature: OSType(0x474C_4153), id: 5),
                                               GetApplicationEventTarget(), 0, &answerRef)
        var screenRef: EventHotKeyRef?
        let screenStatus = RegisterEventHotKey(UInt32(kVK_ANSI_S), UInt32(controlKey | optionKey),
                                               EventHotKeyID(signature: OSType(0x474C_4153), id: 6),
                                               GetApplicationEventTarget(), 0, &screenRef)
        let taken = hotKeysTaken([("Space", status), ("R", recordStatus), ("D", dictateStatus), ("A", assistStatus), ("Return", answerStatus), ("S", screenStatus)])
        if !taken.isEmpty {
            NSLog("Glassglow: could not register global shortcuts: %@", taken.joined(separator: ", "))
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                self?.flash("Another app is using Control+Option+" + taken.joined(separator: ", ") + ", so it won't work here", seconds: 8)
            }
        }
    }

    /// The keys whose registration failed.
    func hotKeysTaken(_ results: [(String, OSStatus)]) -> [String] {
        results.filter { $0.1 != noErr }.map { $0.0 }
    }
}
