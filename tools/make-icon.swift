// Draws the app icon: a receipt with an orange tick. Usage: make-icon out.png
import AppKit

let S: CGFloat = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(S), pixelsHigh: Int(S), bitsPerSample: 8, samplesPerPixel: 4,
                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

// Background tile (macOS icon grid: 824px square with ~185px corner radius, centred).
let tile = NSRect(x: 100, y: 100, width: 824, height: 824)
NSColor(red: 0.11, green: 0.11, blue: 0.11, alpha: 1).setFill()
NSBezierPath(roundedRect: tile, xRadius: 185, yRadius: 185).fill()

// Receipt paper with a zig-zag tear at the bottom.
let paper = NSBezierPath()
let left: CGFloat = 330, right: CGFloat = 694, top: CGFloat = 800, bottom: CGFloat = 250
paper.move(to: NSPoint(x: left, y: top))
paper.line(to: NSPoint(x: right, y: top))
paper.line(to: NSPoint(x: right, y: bottom))
let teeth = 7
let w = (right - left) / CGFloat(teeth)
for i in 0..<teeth {
    let x = right - CGFloat(i) * w
    paper.line(to: NSPoint(x: x - w / 2, y: bottom + 26))
    paper.line(to: NSPoint(x: x - w, y: bottom))
}
paper.close()
NSColor(red: 0.988, green: 0.988, blue: 0.988, alpha: 1).setFill()
paper.fill()

// Printed lines.
NSColor(red: 0.11, green: 0.11, blue: 0.11, alpha: 0.18).setFill()
for (i, len) in [250, 190, 230, 150].enumerated() {
    NSBezierPath(roundedRect: NSRect(x: left + 52, y: top - 92 - CGFloat(i) * 62, width: CGFloat(len), height: 22), xRadius: 11, yRadius: 11).fill()
}

// Orange tick badge.
let c = NSPoint(x: 650, y: 330), r: CGFloat = 150
NSColor(red: 0.85, green: 0.384, blue: 0.169, alpha: 1).setFill()
NSBezierPath(ovalIn: NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)).fill()
let tick = NSBezierPath()
tick.move(to: NSPoint(x: c.x - 66, y: c.y + 4))
tick.line(to: NSPoint(x: c.x - 18, y: c.y - 48))
tick.line(to: NSPoint(x: c.x + 72, y: c.y + 56))
tick.lineWidth = 38
tick.lineCapStyle = .round
tick.lineJoinStyle = .round
NSColor.white.setStroke()
tick.stroke()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
