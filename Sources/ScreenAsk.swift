// Asking about what is on the screen: a picture of the display (without this
// app's own windows) is attached to the chat and sent with a short request.
// For a coding problem or a slide the other person is showing.

import Cocoa
import ScreenCaptureKit
import WebKit

enum ScreenShot {
    /// A JPEG of the display the pointer is on, leaving this app out.
    static func take() async throws -> Data {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let pointer = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? NSScreen.main
        let number = screen?.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
        guard let display = content.displays.first(where: { $0.displayID == number }) ?? content.displays.first else {
            throw ListenError(step: "Finding the display", code: -1)
        }
        let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
        let filter = SCContentFilter(display: display, excludingApplications: own, exceptingWindows: [])
        let config = SCStreamConfiguration()
        // Large enough to read code, small enough to upload quickly.
        let scale = min(2.0, max(1.0, 1800.0 / Double(display.width)))
        config.width = Int(Double(display.width) * scale)
        config.height = Int(Double(display.height) * scale)
        config.showsCursor = false
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        guard let data = NSBitmapImageRep(cgImage: image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) else {
            throw ListenError(step: "Encoding the picture", code: -2)
        }
        return data
    }
}

extension AppDelegate {
    @objc func askAboutScreen() {
        guard !screenAskBusy else { return }
        screenAskBusy = true
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.stringValue = "Taking a picture of the screen…"
        if let path = environment["GLASS_DEBUG_SCREEN_FILE"] {
            // Development: a picture from disk, so no screen is captured.
            let data = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
            return attachAndAsk(data)
        }
        Task {
            do {
                let data = try await ScreenShot.take()
                await MainActor.run { self.attachAndAsk(data) }
            } catch {
                dlog("screen ask failed:", error)
                await MainActor.run {
                    self.screenAskBusy = false
                    self.flash("Can't see the screen. Allow Glassglow under Screen & System Audio Recording in System Settings", seconds: 7)
                }
            }
        }
    }

    private func attachAndAsk(_ data: Data) {
        let request = assist.running
            ? "This is on my screen right now. Help me answer it, in the same way as before."
            : "Look at this picture of my screen. If it shows a problem or a question, answer it: the approach in one line first, then the solution (code if it is a coding problem), then anything I should watch out for."
        dlog("screen ask: picture of", data.count, "bytes")
        let dry = environment["GLASS_DEBUG_ASSIST_DRY"] != nil
        let script = """
            if (!window.__glass || !window.__glass.attach) return 'no-input';
            const attached = await window.__glass.attach(data, 'screen.jpg', 'image/jpeg');
            if (attached !== 'attached' || dry) return attached;
            return await window.__glass.ask(text, 30000);
            """
        webView.callAsyncJavaScript(
            script, arguments: ["data": data.base64EncodedString(), "text": request, "dry": dry], in: nil, in: .page) { [weak self] result in
            guard let self = self else { return }
            self.screenAskBusy = false
            var outcome = "failed"
            if case .success(let value) = result, let value = value as? String { outcome = value }
            dlog("screen ask:", outcome)
            switch outcome {
            case "sent": self.flash("Asked about the screen", seconds: 3)
            case "attached": self.flash("The picture is attached", seconds: 3)
            case "draft": self.flash("The picture is attached, but your own text is in the box, so nothing was sent", seconds: 6)
            case "typed": self.flash("The picture and request are in the box, but the page would not send them", seconds: 6)
            case "no-file": self.flash("This page has nowhere to attach a picture", seconds: 5)
            default: self.flash("No input box on this page for the picture", seconds: 4)
            }
        }
    }
}
