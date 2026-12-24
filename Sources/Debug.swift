import Cocoa
import WebKit

// Checks used while developing. They run only when asked for by environment
// variable (GLASS_DEBUG_*, GLASS_TEST_*); a normal launch never reaches them.

extension AppDelegate {
    /// A test copy can open a menu by itself, so a capture test can look at it.
    func debugPopMenu() {
        guard let wait = Double(environment["GLASS_DEBUG_POPMENU"] ?? "") else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            guard let self = self, let view = self.window.contentView, let menu = NSApp.mainMenu?.item(withTitle: "View")?.submenu else { return }
            dlog("popping a menu")
            menu.popUp(positioning: nil, at: NSPoint(x: 40, y: view.bounds.height - 60), in: view)
        }
    }

    /// Logs which cursor is showing and why, whenever that changes.
    func debugWatchCursor() {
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

    /// Checks used while developing; they run only when asked for by environment variable.
    func runListenTests() {
        if let next = environment["GLASS_DEBUG_THEN_URL"].flatMap(URL.init(string:)), !wentToSecondURL {
            // Go on to a second page first, to check moving between sites.
            wentToSecondURL = true
            webView.load(URLRequest(url: next))
            DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.runListenTests() }
            return
        }
        if let js = environment["GLASS_DEBUG_EVAL"] {
            // A function body: it may await, so a check can wait for the page to settle.
            webView.callAsyncJavaScript(js, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case .success(let value): dlog("eval:", value)
                case .failure(let error): dlog("eval:", error)
                }
            }
        }
        if let path = environment["GLASS_TEST_AUDIO"] {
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
        if environment["GLASS_TEST_INSERT"] != nil {
            addToChat("glass chat insert test") { _ in
                self.webView.evaluateJavaScript(
                    "(() => { const e = document.querySelector('#prompt-textarea') || document.querySelector('textarea'); return e ? (e.isContentEditable ? e.innerText : e.value) : 'none'; })()"
                ) { value, _ in dlog("input now holds:", value ?? "nil") }
            }
        }
        if environment["GLASS_TEST_TAP"] != nil {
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
        guard let path = environment["GLASS_DEBUG_SNAPSHOT"] else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + (Double(environment["GLASS_DEBUG_SNAPSHOT_DELAY"] ?? "") ?? 5)) {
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
}
