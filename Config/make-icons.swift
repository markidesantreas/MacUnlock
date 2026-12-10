// Draws the app icons (lock + eye, with a laptop or phone badge). Run from the repo root: swift Config/make-icons.swift
// The macOS 1024 PNG is then resized into the iconset sizes with `sips -z` and removed (see Contents.json).
import AppKit

enum Badge { case laptop, phone }

func icon(_ badge: Badge, macShape: Bool) -> Data {
    let S: CGFloat = 1024
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 1024, pixelsHigh: 1024, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let blueTop = NSColor(red: 0.29, green: 0.56, blue: 1.0, alpha: 1), blueBottom = NSColor(red: 0.10, green: 0.27, blue: 0.80, alpha: 1)
    let deep = NSColor(red: 0.08, green: 0.20, blue: 0.62, alpha: 1)

    // Background: full square on iOS (the system masks it), inset rounded square with shadow on macOS.
    let bg = macShape ? NSRect(x: 100, y: 100, width: 824, height: 824) : NSRect(x: 0, y: 0, width: S, height: S)
    let bgPath = macShape ? NSBezierPath(roundedRect: bg, xRadius: 185, yRadius: 185) : NSBezierPath(rect: bg)
    if macShape {
        NSGraphicsContext.saveGraphicsState()
        let sh = NSShadow(); sh.shadowBlurRadius = 20; sh.shadowOffset = NSSize(width: 0, height: -10)
        sh.shadowColor = NSColor.black.withAlphaComponent(0.3); sh.set()
        blueBottom.setFill(); bgPath.fill()
        NSGraphicsContext.restoreGraphicsState()
    }
    NSGradient(starting: blueTop, ending: blueBottom)!.draw(in: bgPath, angle: -90)

    // Everything else is laid out in a unit box that maps onto the background.
    let u = bg.width / 1024
    func r(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> NSRect {
        NSRect(x: bg.minX + x * u, y: bg.minY + y * u, width: w * u, height: h * u)
    }
    func p(_ x: CGFloat, _ y: CGFloat) -> NSPoint { NSPoint(x: bg.minX + x * u, y: bg.minY + y * u) }

    // Lock shackle.
    let shackle = NSBezierPath()
    shackle.move(to: p(352, 520)); shackle.line(to: p(352, 650))
    shackle.appendArc(withCenter: p(512, 650), radius: 160 * u, startAngle: 180, endAngle: 0, clockwise: true)
    shackle.line(to: p(672, 520))
    shackle.lineWidth = 64 * u; shackle.lineCapStyle = .round
    NSColor.white.withAlphaComponent(0.92).setStroke(); shackle.stroke()

    // Lock body.
    let body = NSBezierPath(roundedRect: r(252, 200, 520, 380), xRadius: 70 * u, yRadius: 70 * u)
    NSColor.white.setFill(); body.fill()

    // Eye on the body: almond outline, iris, pupil, highlight.
    let cx: CGFloat = 512, cy: CGFloat = 390, ew: CGFloat = 170, eh: CGFloat = 105
    let eye = NSBezierPath()
    eye.move(to: p(cx - ew, cy))
    eye.curve(to: p(cx + ew, cy), controlPoint1: p(cx - ew * 0.45, cy + eh * 1.35), controlPoint2: p(cx + ew * 0.45, cy + eh * 1.35))
    eye.curve(to: p(cx - ew, cy), controlPoint1: p(cx + ew * 0.45, cy - eh * 1.35), controlPoint2: p(cx - ew * 0.45, cy - eh * 1.35))
    eye.close()
    deep.setFill(); eye.fill()
    NSColor.white.setFill(); NSBezierPath(ovalIn: r(cx - 78, cy - 78, 156, 156)).fill()
    blueBottom.setFill(); NSBezierPath(ovalIn: r(cx - 60, cy - 60, 120, 120)).fill()
    deep.setFill(); NSBezierPath(ovalIn: r(cx - 30, cy - 30, 60, 60)).fill()
    NSColor.white.setFill(); NSBezierPath(ovalIn: r(cx + 10, cy + 18, 24, 24)).fill()

    // Badge, bottom right: white disc with the device glyph.
    let bc = p(800, 220), br = 150 * u
    NSGraphicsContext.saveGraphicsState()
    let sh = NSShadow(); sh.shadowBlurRadius = 18 * u; sh.shadowOffset = NSSize(width: 0, height: -6 * u)
    sh.shadowColor = NSColor.black.withAlphaComponent(0.25); sh.set()
    NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: bc.x - br, y: bc.y - br, width: br * 2, height: br * 2)).fill()
    NSGraphicsContext.restoreGraphicsState()
    deep.setFill(); deep.setStroke()
    switch badge {
    case .laptop:
        let screen = NSBezierPath(roundedRect: r(800 - 92, 220 - 22, 184, 118), xRadius: 14 * u, yRadius: 14 * u)
        screen.lineWidth = 20 * u; screen.stroke()
        NSBezierPath(roundedRect: r(800 - 122, 220 - 60, 244, 26), xRadius: 13 * u, yRadius: 13 * u).fill()
    case .phone:
        let phone = NSBezierPath(roundedRect: r(800 - 56, 220 - 98, 112, 196), xRadius: 24 * u, yRadius: 24 * u)
        phone.lineWidth = 20 * u; phone.stroke()
        NSBezierPath(roundedRect: r(800 - 22, 220 + 64, 44, 12), xRadius: 6 * u, yRadius: 6 * u).fill()
    }
    NSGraphicsContext.current = nil
    return rep.representation(using: .png, properties: [:])!
}

let root = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ".")
try icon(.phone, macShape: false).write(to: root.appendingPathComponent("iOS/Assets.xcassets/AppIcon.appiconset/icon-1024.png"))
try icon(.laptop, macShape: true).write(to: root.appendingPathComponent("macOS/Assets.xcassets/AppIcon.appiconset/icon-1024.png"))
