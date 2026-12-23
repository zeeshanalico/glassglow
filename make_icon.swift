// Draws the app icon (a frosted chat bubble on a soft gradient) as a 1024px PNG.
// Usage: swift make_icon.swift <output.png>
import Cocoa

let size: CGFloat = 1024
let out = CommandLine.arguments[1]

let rep = NSBitmapImageRep(
    bitmapDataPlanes: nil, pixelsWide: Int(size), pixelsHigh: Int(size), bitsPerSample: 8,
    samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
    bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Background tile
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
let tilePath = NSBezierPath(roundedRect: tile, xRadius: 186, yRadius: 186)
NSGradient(colors: [
    NSColor(calibratedRed: 0.36, green: 0.80, blue: 0.86, alpha: 1),
    NSColor(calibratedRed: 0.33, green: 0.47, blue: 0.93, alpha: 1),
    NSColor(calibratedRed: 0.52, green: 0.33, blue: 0.86, alpha: 1),
])!.draw(in: tilePath, angle: -55)

// Soft light blobs so the bubble has something to "refract"
NSGraphicsContext.saveGraphicsState()
tilePath.addClip()
NSColor(calibratedWhite: 1, alpha: 0.28).setFill()
NSBezierPath(ovalIn: NSRect(x: 80, y: 560, width: 520, height: 520)).fill()
NSColor(calibratedRed: 1, green: 0.75, blue: 0.9, alpha: 0.30).setFill()
NSBezierPath(ovalIn: NSRect(x: 560, y: 60, width: 460, height: 460)).fill()
NSGraphicsContext.restoreGraphicsState()

// Chat bubble
let bubble = NSBezierPath(roundedRect: NSRect(x: 262, y: 372, width: 500, height: 360), xRadius: 120, yRadius: 120)
let tail = NSBezierPath()
tail.move(to: NSPoint(x: 350, y: 400))
tail.line(to: NSPoint(x: 318, y: 282))
tail.line(to: NSPoint(x: 470, y: 380))
tail.close()
bubble.append(tail)

let shadow = NSShadow()
shadow.shadowColor = NSColor(calibratedWhite: 0, alpha: 0.22)
shadow.shadowBlurRadius = 40
shadow.shadowOffset = NSSize(width: 0, height: -16)
NSGraphicsContext.saveGraphicsState()
shadow.set()
NSColor(calibratedWhite: 1, alpha: 0.34).setFill()
bubble.fill()
NSGraphicsContext.restoreGraphicsState()

NSGradient(colors: [
    NSColor(calibratedWhite: 1, alpha: 0.55),
    NSColor(calibratedWhite: 1, alpha: 0.10),
])!.draw(in: bubble, angle: -90)
NSColor(calibratedWhite: 1, alpha: 0.85).setStroke()
bubble.lineWidth = 7
bubble.stroke()

// Three dots
NSColor(calibratedWhite: 1, alpha: 0.95).setFill()
for i in 0..<3 {
    NSBezierPath(ovalIn: NSRect(x: 386 + CGFloat(i) * 96, y: 524, width: 58, height: 58)).fill()
}

NSGraphicsContext.current?.flushGraphics()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
