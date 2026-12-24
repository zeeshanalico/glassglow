import Cocoa
import WebKit

// Page loads, popups, downloads, and the dialogs a page can ask for.

extension AppDelegate: WKNavigationDelegate, WKUIDelegate, WKDownloadDelegate {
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
        arrivePage()
        statusLabel.textColor = .secondaryLabelColor
        let failed = (error as NSError).userInfo[NSURLErrorFailingURLErrorKey] as? URL
        // With nothing on screen the load is tried again; with an earlier page
        // still showing, that page stays and the message just goes away.
        let nothingShown = webView.url == nil || webView.url == failed
        let message = nothingShown ? "Can't reach \(providerName). Trying again…" : "Can't reach \(providerName)"
        statusLabel.stringValue = message
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self = self else { return }
            if self.statusLabel.stringValue == message { self.statusLabel.stringValue = "" }
            guard !self.webView.isLoading, self.webView.url == nil || self.webView.url == failed else { return }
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

    /// Glass only suits the assistants' own pages. Anything else (sign-in pages
    /// especially) gets a normal solid page so its text stays readable.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        dlog("commit", short(webView.url))
        guard webView === self.webView else { return }
        let glassy = isGlassPage(webView.url)
        let google = glassy && (webView.url?.host?.lowercased().hasSuffix("google.com") ?? false)
        // Google follows the system's light or dark setting; dark suits glass.
        webView.appearance = google ? NSAppearance(named: .darkAqua) : nil
        webView.setValue(!glassy, forKey: "drawsBackground")
        // A page faded out for a switch comes back once the new one has had a
        // moment to draw (zen keeps it unseen itself until it is arranged).
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.arrivePage() }
        // Going back or forward can land on the other assistant; the switch's
        // wording and New Chat follow the one that is showing.
        if glassy {
            let aiMode = google && (webView.url?.query ?? "").contains("udm=50")
            if aiMode != usingGoogle, aiMode || !google {
                defaults.set(aiMode ? "google" : "chatgpt", forKey: "provider")
                refreshProvider()
            }
        }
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
        arrivePage()
        scheduleHealthCheck()
        debugAfterLoad()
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
        // The two assistants' own pages may use the microphone (macOS still asks
        // once for the app itself); anything else has to ask.
        let ours = host == "chatgpt.com" || host.hasSuffix(".chatgpt.com") || host == "www.google.com" || host == "google.com"
        decisionHandler(ours ? .grant : .prompt)
    }
}
