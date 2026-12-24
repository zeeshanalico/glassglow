// Does a live screen share see Glassglow's windows?
//
//   swiftc -O tools/sharetest.swift -o /tmp/sharetest && /tmp/sharetest
//
// It records the screen the way a meeting app does (a ScreenCaptureKit
// stream, started, stopped and started again), limited to Glassglow's own
// windows so that whatever covers them does not matter, and reports how much
// of the picture was not empty. With "Hide from Screen Sharing" on, the
// answer should be 0. The terminal you run it from needs Screen Recording
// permission. It tests this Mac's capture path, not Zoom's or Teams' own.
import ScreenCaptureKit
import AppKit
import CoreImage

final class Counter: NSObject, SCStreamOutput {
    var frames = 0, most = 0, total = 0
    func stream(_ stream: SCStream, didOutputSampleBuffer buffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, let image = buffer.imageBuffer else { return }
        CVPixelBufferLockBaseAddress(image, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(image, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(image) else { return }
        let w = CVPixelBufferGetWidth(image), h = CVPixelBufferGetHeight(image), row = CVPixelBufferGetBytesPerRow(image)
        var seen = 0, points = 0
        for y in stride(from: 0, to: h, by: 8) {
            let line = base.advanced(by: y * row).assumingMemoryBound(to: UInt8.self)
            for x in stride(from: 0, to: w, by: 8) {
                points += 1
                // BGRA: anything drawn at all, in colour or in alpha
                if line[x * 4 + 3] > 12 && (line[x * 4] > 6 || line[x * 4 + 1] > 6 || line[x * 4 + 2] > 6) { seen += 1 }
            }
        }
        frames += 1; total = points
        if seen >= most, let path = ProcessInfo.processInfo.environment["SHARETEST_SAVE"] {
            // Keep the fullest frame as a picture, to look at what was seen.
            let ci = CIImage(cvPixelBuffer: image)
            if let cg = CIContext().createCGImage(ci, from: ci.extent) {
                try? NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(path)-\(w)x\(h).png"))
            }
        }
        most = max(most, seen)
    }
}

func record(_ filter: SCContentFilter, width: Int, height: Int, seconds: Double) async throws -> Counter {
    let cfg = SCStreamConfiguration()
    cfg.width = width; cfg.height = height
    cfg.pixelFormat = kCVPixelFormatType_32BGRA
    cfg.showsCursor = false
    cfg.backgroundColor = .clear
    cfg.minimumFrameInterval = CMTime(value: 1, timescale: 10)
    let counter = Counter()
    let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
    try stream.addStreamOutput(counter, type: .screen, sampleHandlerQueue: DispatchQueue(label: "frames"))
    try await stream.startCapture()
    try await Task.sleep(nanoseconds: UInt64(seconds * 1e9))
    try await stream.stopCapture()
    return counter
}

// sharetest [seconds] [process id]: the id limits the test to one copy of the app.
let seconds = Double(CommandLine.arguments.dropFirst().first ?? "") ?? 3
let only = CommandLine.arguments.count > 2 ? Int32(CommandLine.arguments[2]) : nil
let done = DispatchSemaphore(value: 0)
Task {
    do {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        let apps = content.applications.filter { $0.applicationName == "Glassglow" && (only == nil || $0.processID == only) }
        let windows = content.windows.filter { w in apps.contains { $0.processID == w.owningApplication?.processID } && w.frame.width > 100 && w.frame.height > 100 }
        guard let display = content.displays.first, !apps.isEmpty else { print("Glassglow is not running, or has no window on screen."); done.signal(); return }
        print("Glassglow windows listed to capturers:", windows.count)
        for round in 1...2 { // a share that is stopped and started again
            let c = try await record(SCContentFilter(display: display, including: apps, exceptingWindows: []),
                                     width: Int(display.frame.width), height: Int(display.frame.height), seconds: seconds)
            print("whole-screen stream \(round): \(c.frames) frames, at most \(c.most) of \(c.total) sample points show Glassglow")
        }
        for w in windows {
            let c = try await record(SCContentFilter(desktopIndependentWindow: w), width: Int(w.frame.width), height: Int(w.frame.height), seconds: seconds)
            print("single-window stream (\(Int(w.frame.width))x\(Int(w.frame.height))): \(c.frames) frames, at most \(c.most) of \(c.total) sample points show Glassglow")
        }
    } catch { print("ScreenCaptureKit error:", error.localizedDescription) }
    done.signal()
}
done.wait()
