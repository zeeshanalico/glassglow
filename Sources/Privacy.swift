import Cocoa
import CoreAudio

/// Keeping the app out of other people's view of the screen. Best effort:
/// macOS offers no guaranteed way to stay out of a capture.
///
/// 1. Every window the app puts on screen (the main one, popovers, menus,
///    tooltips) is marked "do not share" at the moment it is ordered in.
/// 2. Optionally, the main window is taken off screen while the screen is
///    being captured, which does not depend on the capturing app at all.

/// Read by the window hook below; set from the menu switch.
var hideWindowsFromSharing = false

extension NSWindow {
    /// Stands in for orderWindow(_:relativeTo:), which every way of showing a
    /// window ends in. (After the exchange, calling this name runs the original.)
    @objc func glass_orderWindow(_ place: NSWindow.OrderingMode, relativeTo other: Int) {
        if hideWindowsFromSharing, place != .out, sharingType != .none { sharingType = .none }
        glass_orderWindow(place, relativeTo: other)
    }

    static let hookOrdering: Void = {
        guard let original = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.order(_:relativeTo:))),
              let mine = class_getInstanceMethod(NSWindow.self, #selector(NSWindow.glass_orderWindow(_:relativeTo:))) else { return }
        method_exchangeImplementations(original, mine)
    }()
}

extension AppDelegate {
    var hidesWhileShared: Bool {
        environment["GLASS_DEBUG_SHAREWATCH"] != nil || defaults.bool(forKey: "hideWhileShared")
    }

    func startPrivacy() {
        _ = NSWindow.hookOrdering
        // A second net: anything the hook missed is caught on the next pass
        // of the event loop.
        NotificationCenter.default.addObserver(forName: NSApplication.didUpdateNotification, object: nil, queue: .main) { [weak self] _ in
            guard let self = self, self.hiddenFromSharing else { return }
            for w in NSApp.windows where w.sharingType != .none { w.sharingType = .none }
        }
        // Menus run their own event loop, so the pass above does not happen
        // while one is open: a timer that also fires then covers them.
        let sweep = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in
            guard let self = self, self.hiddenFromSharing else { return }
            for w in NSApp.windows where w.sharingType != .none {
                dlog("late hide:", w.className, w.windowNumber)
                w.sharingType = .none
            }
        }
        RunLoop.main.add(sweep, forMode: .eventTracking)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.watchForCapture() }
    }

    /// Tooltips are little windows of their own, so they go while the app is hidden.
    func setTip(_ button: NSButton?, _ text: String) {
        guard let button = button else { return }
        tips[ObjectIdentifier(button)] = (button, text)
        button.toolTip = hiddenFromSharing ? nil : text
        button.setAccessibilityLabel(text)
    }

    func applyTips() {
        for (button, text) in tips.values { button.toolTip = hiddenFromSharing ? nil : text }
    }

    @objc func toggleHideWhileShared() {
        defaults.set(!defaults.bool(forKey: "hideWhileShared"), forKey: "hideWhileShared")
        shareItem?.state = hidesWhileShared ? .on : .off
        if !hidesWhileShared { captureEnded() }
        flash(hidesWhileShared ? "The window will hide while the screen is captured" : "The window stays put while the screen is captured", seconds: 3)
    }

    // MARK: Noticing a capture

    /// macOS shows its recording indicator while anything captures the screen:
    /// a small window of the window server, far above everything else. The
    /// same indicator lights for the microphone, so when a microphone is in
    /// use the indicator alone proves nothing, and only a known sharing
    /// helper (Zoom's) counts.
    func screenIsCaptured() -> Bool {
        let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        var indicator = false, helper = false
        for w in all {
            let owner = w[kCGWindowOwnerName as String] as? String ?? ""
            let layer = w[kCGWindowLayer as String] as? Int ?? 0
            let bounds = w[kCGWindowBounds as String] as? [String: Any]
            let width = bounds?["Width"] as? Double ?? 0
            if owner == "Window Server", layer > 2_000_000_000, width > 0, width < 80 { indicator = true }
            if owner == "CptHost" { helper = true }
        }
        if helper || NSWorkspace.shared.runningApplications.contains(where: { $0.localizedName == "CptHost" }) { return true }
        // The app's own listening lights the same indicator as a capture, so
        // while it listens the indicator proves nothing; the helper still does.
        if listener.state == .recording || assist.running { return false }
        // Measured: the indicator is the same two windows for the microphone,
        // for a capture and for both, and it stays lit about three seconds
        // after either stops. So it only counts once the microphone has been
        // quiet for a while.
        if microphoneInUse() { lastMicrophoneUse = Date() }
        return indicator && Date().timeIntervalSince(lastMicrophoneUse) > 6
    }

    func microphoneInUse() -> Bool {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device) == noErr else { return false }
        var running = UInt32(0)
        size = UInt32(MemoryLayout<UInt32>.size)
        address.mSelector = kAudioDevicePropertyDeviceIsRunningSomewhere
        guard AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr else { return false }
        return running != 0
    }

    private func watchForCapture() {
        guard hidesWhileShared else { return }
        let captured = screenIsCaptured()
        // Two readings in a row to hide, and four clear seconds to come back,
        // so a flicker of the indicator changes nothing.
        captureReadings = captured ? min(max(captureReadings, 0) + 1, 2) : max(min(captureReadings, 0) - 1, -4)
        if captureReadings == 2, !captureSeen {
            captureSeen = true
            dlog("share watch: capture started")
            if window.isVisible {
                hidForCapture = true
                window.orderOut(nil)
            }
        } else if captureReadings == -4, captureSeen {
            captureEnded()
        }
    }

    func captureEnded() {
        guard captureSeen else { return }
        captureSeen = false
        captureReadings = 0
        dlog("share watch: capture ended")
        if hidForCapture {
            hidForCapture = false
            window.orderFront(nil) // back where it was, without taking the keyboard
            flash("Screen capture ended", seconds: 2.5)
        }
    }
}
