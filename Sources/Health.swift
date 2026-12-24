import Cocoa
import WebKit

/// Two safety nets for a page the app does not control.
///
/// 1. A self-check: a few seconds after a chat page loads, the page script
///    says whether the pieces it leans on are still there. If not, the app
///    says so and looks for an update.
/// 2. An update check: once a day (and on request) the app asks GitHub for
///    the latest release and offers it when it is newer. Nothing about the
///    user is sent; nothing is downloaded or installed by the app itself.
let releasesAPI = URL(string: "https://api.github.com/repos/zeeshanalico/glassglow/releases/latest")!
let releasesPage = URL(string: "https://github.com/zeeshanalico/glassglow/releases/latest")!

/// "v2.10.1" is newer than "2.9": compared number by number, not as text.
func isNewer(_ candidate: String, than current: String) -> Bool {
    func parts(_ text: String) -> [Int] {
        text.trimmingCharacters(in: CharacterSet(charactersIn: "vV ")).split(separator: ".").map { Int($0.prefix { $0.isNumber }) ?? 0 }
    }
    let a = parts(candidate), b = parts(current)
    for i in 0..<max(a.count, b.count) {
        let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
        if x != y { return x > y }
    }
    return false
}

extension AppDelegate {
    var currentVersion: String {
        environment["GLASS_DEBUG_VERSION"] ?? (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0")
    }
    var checksAutomatically: Bool {
        get { defaults.object(forKey: "autoUpdateCheck") == nil ? true : defaults.bool(forKey: "autoUpdateCheck") }
        set { defaults.set(newValue, forKey: "autoUpdateCheck") }
    }

    // MARK: Self-check

    /// Called when a page has finished loading. The page gets time to settle,
    /// and a problem has to be there twice before anything is said.
    func scheduleHealthCheck() {
        healthTurn += 1
        let mine = healthTurn
        let first = Double(environment["GLASS_DEBUG_HEALTH_DELAY"] ?? "") ?? 8
        DispatchQueue.main.asyncAfter(deadline: .now() + first) { [weak self] in
            self?.readHealth(turn: mine) { missing in
                guard !missing.isEmpty else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + first * 0.75) {
                    self?.readHealth(turn: mine) { again in
                        let both = again.filter { missing.contains($0) }
                        if !both.isEmpty { self?.pageHasChanged(both) }
                    }
                }
            }
        }
    }

    private func readHealth(turn: Int, then done: @escaping ([String]) -> Void) {
        guard turn == healthTurn, isGlassPage(webView.url), window.isVisible, !NSApp.isHidden else { return }
        // A chat page without the page script at all is the worst case of "changed".
        let js = "window.__glass && window.__glass.health ? window.__glass.health() : JSON.stringify({checked: true, missing: ['page script']})"
        webView.evaluateJavaScript(js) { [weak self] result, _ in
            guard let self = self, turn == self.healthTurn,
                  let text = result as? String, let data = text.data(using: .utf8),
                  let report = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  report["checked"] as? Bool == true else { return }
            var missing = report["missing"] as? [String] ?? []
            if let forced = environment["GLASS_DEBUG_HEALTH_MISSING"] { missing.append(forced) }
            dlog("health:", missing.isEmpty ? "ok" : missing.joined(separator: ", "))
            done(missing)
        }
    }

    /// Said once per assistant per launch, so it informs without nagging.
    private func pageHasChanged(_ missing: [String]) {
        let name = providerName
        guard !warnedAbout.contains(name) else { return }
        warnedAbout.insert(name)
        let what = missing.joined(separator: ", ")
        dlog("page changed:", name, what)
        healthItem?.title = "\(name) Has Changed: \(what)"
        healthItem?.isHidden = false
        flash("\(name) seems to have changed (\(what)). Checking for a Glassglow update…", seconds: 8)
        checkForUpdates(manual: false, becauseOf: "\(name) seems to have changed (\(what))")
    }

    // MARK: Updates

    func startUpdateChecks() {
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            self?.showPendingUpdate()
        }
        let tick = { [weak self] in
            guard let self = self, self.checksAutomatically else { return }
            let last = self.defaults.double(forKey: "lastUpdateCheck")
            if Date().timeIntervalSince1970 - last > 24 * 3600 { self.checkForUpdates(manual: false) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 15, execute: tick)
        Timer.scheduledTimer(withTimeInterval: 3 * 3600, repeats: true) { _ in tick() }
    }

    @objc func checkForUpdatesNow() { checkForUpdates(manual: true) }

    @objc func toggleAutoUpdateCheck() {
        checksAutomatically.toggle()
        autoUpdateItem?.state = checksAutomatically ? .on : .off
    }

    @objc func openDownloadPage() { NSWorkspace.shared.open(updateURL ?? releasesPage) }

    func checkForUpdates(manual: Bool, becauseOf reason: String? = nil) {
        guard !updateCheckRunning else { return }
        updateCheckRunning = true
        var request = URLRequest(url: releasesAPI, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Glassglow", forHTTPHeaderField: "User-Agent")
        URLSession(configuration: .ephemeral).dataTask(with: request) { [weak self] data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let tag = json?["tag_name"] as? String
            let page = (json?["html_url"] as? String).flatMap(URL.init(string:))
            DispatchQueue.main.async {
                guard let self = self else { return }
                self.updateCheckRunning = false
                guard code == 200, let tag = tag else {
                    dlog("update check failed:", code, error?.localizedDescription ?? "")
                    if manual { self.flash("Could not check for updates. Try again later.", seconds: 5) }
                    else if let reason = reason { self.flash("\(reason). Copy Diagnostics is in the View menu.", seconds: 8) }
                    return
                }
                self.defaults.set(Date().timeIntervalSince1970, forKey: "lastUpdateCheck")
                let latest = tag.trimmingCharacters(in: CharacterSet(charactersIn: "vV "))
                dlog("update check: latest", latest, "current", self.currentVersion)
                guard isNewer(latest, than: self.currentVersion) else {
                    if manual { self.flash("Glassglow \(self.currentVersion) is the latest version.", seconds: 5) }
                    else if let reason = reason { self.flash("\(reason). No update yet; Copy Diagnostics is in the View menu.", seconds: 10) }
                    return
                }
                // Only ever a page on the project's own GitHub.
                if let page = page, page.host == "github.com", page.path.hasPrefix("/zeeshanalico/glassglow/") { self.updateURL = page }
                self.updateItem?.title = "Glassglow \(latest) Is Available…"
                self.updateItem?.isHidden = false
                if !manual, reason == nil, self.defaults.string(forKey: "skippedVersion") == latest { return }
                self.pendingUpdate = (latest, reason)
                self.showPendingUpdate()
            }
        }.resume()
    }

    /// The offer waits until Glassglow is the app in front, so it never
    /// interrupts work in another app.
    private func showPendingUpdate() {
        guard let (latest, reason) = pendingUpdate, NSApp.isActive, !updateAlertShowing else { return }
        pendingUpdate = nil
        updateAlertShowing = true
        defer { updateAlertShowing = false }
        let alert = NSAlert()
        alert.messageText = "Glassglow \(latest) is available"
        alert.informativeText = (reason.map { "\($0), and a newer version may fix it. " } ?? "") +
            "You have \(currentVersion). Download opens the release page in your browser; replace the app in Applications with the new one."
        alert.addButton(withTitle: "Download")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "Skip This Version")
        dlog("update offered:", latest)
        if environment["GLASS_DEBUG_NO_ALERT"] != nil { return }
        switch alert.runModal() {
        case .alertFirstButtonReturn: openDownloadPage()
        case .alertThirdButtonReturn: defaults.set(latest, forKey: "skippedVersion")
        default: break
        }
    }
}
