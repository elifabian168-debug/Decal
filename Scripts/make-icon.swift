import AppKit

// Draws Decal's app icon as a 1024x1024 PNG. Usage: make-icon <output.png>
// Scripts/make-icon.sh turns that PNG into Resources/AppIcon.icns.

let side = 1024
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

let indigo = NSColor(srgbRed: 0.33, green: 0.30, blue: 0.93, alpha: 1)
let pink = NSColor(srgbRed: 0.98, green: 0.45, blue: 0.62, alpha: 1)

// Background tile in the standard macOS icon shape.
let tile = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
NSGradient(starting: indigo, ending: pink)!.draw(in: tile, angle: 55)

/// A rounded card rotated around its own center.
func card(center: NSPoint, size: CGFloat, degrees: CGFloat, color: NSColor, shadow: Bool) -> NSBezierPath {
    let path = NSBezierPath(roundedRect: NSRect(x: -size / 2, y: -size / 2, width: size, height: size),
                            xRadius: size * 0.2, yRadius: size * 0.2)
    var transform = AffineTransform(translationByX: center.x, byY: center.y)
    transform.rotate(byDegrees: degrees)
    path.transform(using: transform)
    NSGraphicsContext.saveGraphicsState()
    if shadow {
        let s = NSShadow()
        s.shadowColor = NSColor.black.withAlphaComponent(0.28)
        s.shadowBlurRadius = 36
        s.shadowOffset = NSSize(width: 0, height: -14)
        s.set()
    }
    color.setFill()
    path.fill()
    NSGraphicsContext.restoreGraphicsState()
    return path
}

_ = card(center: NSPoint(x: 430, y: 600), size: 400, degrees: 11, color: NSColor.white.withAlphaComponent(0.34), shadow: false)
let front = card(center: NSPoint(x: 570, y: 450), size: 420, degrees: -7, color: .white, shadow: true)

// A little landscape on the front card, clipped to it: sun and two hills.
NSGraphicsContext.saveGraphicsState()
front.addClip()
pink.setFill()
NSBezierPath(ovalIn: NSRect(x: 620, y: 500, width: 96, height: 96)).fill()
indigo.setFill()
let hills = NSBezierPath()
hills.move(to: NSPoint(x: 280, y: 150)) // runs past the card's edges; the clip trims it
hills.line(to: NSPoint(x: 500, y: 500))
hills.line(to: NSPoint(x: 600, y: 370))
hills.line(to: NSPoint(x: 670, y: 450))
hills.line(to: NSPoint(x: 880, y: 150))
hills.close()
hills.fill()
NSGraphicsContext.restoreGraphicsState()

NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
