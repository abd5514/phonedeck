// Draws PhoneDeck's logo (sea-and-sand colours) into the app icon set, docs/logo.png
// and the iPhone icon (Tools/iPhoneIcon.xcassets).
// Run from the PhoneDeck folder:  swift Tools/make_icon.swift
import AppKit

func c(_ hex: UInt32, _ a: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: a)
}

/// Draws the logo on a 1024 × 1024 canvas (y goes up).
/// `fullBleed`: the iPhone version. iOS rounds the corners itself, so the tile fills
/// the whole square with no margin or shadow.
func draw(_ g: CGContext, fullBleed: Bool = false) {
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    // macOS icon shape: 824-pt rounded square with a soft shadow.
    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let shape: CGPath
    if fullBleed {
        // Stretch the 824-pt tile to the full 1024 square.
        g.scaleBy(x: 1024 / 824, y: 1024 / 824)
        g.translateBy(x: -100, y: -100)
        shape = CGPath(rect: tile, transform: nil)
        g.addPath(shape); g.setFillColor(c(0x0B7F8C)); g.fillPath()
    } else {
        shape = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
        g.saveGState()
        g.setShadow(offset: CGSize(width: 0, height: -14), blur: 28, color: c(0x0C2E36, 0.35))
        g.addPath(shape); g.setFillColor(c(0x0B7F8C)); g.fillPath()
        g.restoreGState()
    }

    g.saveGState()
    g.addPath(shape); g.clip()
    // Sky to sea.
    let sky = CGGradient(colorsSpace: space, colors: [c(0x4CC3D4), c(0x0D83A2), c(0x08646F)] as CFArray,
                         locations: [0, 0.55, 1])!
    g.drawLinearGradient(sky, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // Sun.
    g.setFillColor(c(0xFFC93C, 0.22)); g.fillEllipse(in: CGRect(x: 640, y: 640, width: 260, height: 260))
    g.setFillColor(c(0xFFC93C)); g.fillEllipse(in: CGRect(x: 680, y: 680, width: 180, height: 180))
    // Sand dunes.
    let back = CGMutablePath()
    back.move(to: CGPoint(x: 100, y: 330))
    back.addCurve(to: CGPoint(x: 924, y: 300), control1: CGPoint(x: 360, y: 430), control2: CGPoint(x: 640, y: 210))
    back.addLine(to: CGPoint(x: 924, y: 100)); back.addLine(to: CGPoint(x: 100, y: 100)); back.closeSubpath()
    g.addPath(back); g.setFillColor(c(0xD9B97F)); g.fillPath()
    let front = CGMutablePath()
    front.move(to: CGPoint(x: 100, y: 230))
    front.addCurve(to: CGPoint(x: 924, y: 250), control1: CGPoint(x: 400, y: 150), control2: CGPoint(x: 620, y: 340))
    front.addLine(to: CGPoint(x: 924, y: 100)); front.addLine(to: CGPoint(x: 100, y: 100)); front.closeSubpath()
    g.addPath(front); g.setFillColor(c(0xE3C99A)); g.fillPath()
    g.restoreGState()

    // The phone, standing on the sand.
    let body = CGRect(x: 352, y: 190, width: 300, height: 560)
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -18), blur: 30, color: c(0x0C2E36, 0.45))
    g.addPath(CGPath(roundedRect: body, cornerWidth: 58, cornerHeight: 58, transform: nil))
    g.setFillColor(c(0x0C2E36)); g.fillPath()
    g.restoreGState()
    let screen = body.insetBy(dx: 20, dy: 20)
    let screenPath = CGPath(roundedRect: screen, cornerWidth: 40, cornerHeight: 40, transform: nil)
    g.saveGState()
    g.addPath(screenPath); g.clip()
    let glass = CGGradient(colorsSpace: space, colors: [c(0xE7F7F8), c(0xC9EEF3)] as CFArray, locations: [0, 1])!
    g.drawLinearGradient(glass, start: CGPoint(x: 0, y: screen.maxY), end: CGPoint(x: 0, y: screen.minY), options: [])
    // App tiles on the screen.
    let tiles: [UInt32] = [0x0A6F8A, 0xFFC93C, 0x4CC3D4, 0xE3C99A, 0x0B7F8C, 0x0A6F8A]
    for (i, col) in tiles.enumerated() {
        let x = screen.minX + 36 + CGFloat(i % 3) * 76
        let y = screen.maxY - 110 - CGFloat(i / 3) * 84
        g.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: 56, height: 56), cornerWidth: 15, cornerHeight: 15, transform: nil))
        g.setFillColor(c(col)); g.fillPath()
    }
    g.restoreGState()
    // Camera island.
    g.addPath(CGPath(roundedRect: CGRect(x: 467, y: screen.maxY - 34, width: 70, height: 18), cornerWidth: 9, cornerHeight: 9, transform: nil))
    g.setFillColor(c(0x0C2E36)); g.fillPath()

    // A tap: the Mac's pointer touching the screen, with rings.
    let tap = CGPoint(x: 512, y: 380)
    g.setStrokeColor(c(0x0A6F8A, 0.35)); g.setLineWidth(10)
    g.strokeEllipse(in: CGRect(x: tap.x - 70, y: tap.y - 70, width: 140, height: 140))
    g.setStrokeColor(c(0x0A6F8A, 0.7)); g.setLineWidth(12)
    g.strokeEllipse(in: CGRect(x: tap.x - 40, y: tap.y - 40, width: 80, height: 80))
    // Arrow pointer, tip at the tap point.
    let s: CGFloat = 1.55
    let pts: [(CGFloat, CGFloat)] = [(0, 0), (0, -120), (30, -92), (52, -142), (74, -132), (52, -84), (92, -84)]
    let arrow = CGMutablePath()
    arrow.addLines(between: pts.map { CGPoint(x: tap.x + $0.0 * s * 0.75, y: tap.y + $0.1 * s * 0.75) })
    arrow.closeSubpath()
    g.saveGState()
    g.setShadow(offset: CGSize(width: 0, height: -6), blur: 10, color: c(0x0C2E36, 0.4))
    g.addPath(arrow); g.setFillColor(c(0xFFFFFF)); g.fillPath()
    g.restoreGState()
    g.addPath(arrow); g.setStrokeColor(c(0x0C2E36)); g.setLineWidth(9); g.setLineJoin(.round); g.strokePath()
}

func png(size: Int, to url: URL, fullBleed: Bool = false) throws {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: size, pixelsHigh: size, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    let ctx = NSGraphicsContext(bitmapImageRep: rep)!
    let g = ctx.cgContext
    g.interpolationQuality = .high
    g.scaleBy(x: CGFloat(size) / 1024, y: CGFloat(size) / 1024)
    draw(g, fullBleed: fullBleed)
    ctx.flushGraphics()
    try rep.representation(using: .png, properties: [:])!.write(to: url)
}

let set = URL(fileURLWithPath: "Sources/Assets.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: set, withIntermediateDirectories: true)
var images: [[String: String]] = []
for pt in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(pt)x\(pt)\(scale == 2 ? "@2x" : "").png"
        try png(size: pt * scale, to: set.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(pt)x\(pt)", "scale": "\(scale)x", "filename": name])
    }
}
let contents: [String: Any] = ["images": images, "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: contents, options: [.prettyPrinted, .sortedKeys])
    .write(to: set.appendingPathComponent("Contents.json"))
try JSONSerialization.data(withJSONObject: ["info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
    .write(to: URL(fileURLWithPath: "Sources/Assets.xcassets/Contents.json"))
try FileManager.default.createDirectory(at: URL(fileURLWithPath: "../docs"), withIntermediateDirectories: true)
try png(size: 512, to: URL(fileURLWithPath: "../docs/logo.png"))

// The iPhone icon for WebDriverAgent (Tools/brand_wda.sh puts it into the built app).
let phoneSet = URL(fileURLWithPath: "Tools/iPhoneIcon.xcassets/AppIcon.appiconset")
try FileManager.default.createDirectory(at: phoneSet, withIntermediateDirectories: true)
try png(size: 1024, to: phoneSet.appendingPathComponent("icon_1024.png"), fullBleed: true)
let phoneContents: [String: Any] = [
    "images": [["idiom": "universal", "platform": "ios", "size": "1024x1024", "filename": "icon_1024.png"]],
    "info": ["author": "xcode", "version": 1]]
try JSONSerialization.data(withJSONObject: phoneContents, options: [.prettyPrinted, .sortedKeys])
    .write(to: phoneSet.appendingPathComponent("Contents.json"))
try JSONSerialization.data(withJSONObject: ["info": ["author": "xcode", "version": 1]], options: [.prettyPrinted, .sortedKeys])
    .write(to: URL(fileURLWithPath: "Tools/iPhoneIcon.xcassets/Contents.json"))
print("icons written")
