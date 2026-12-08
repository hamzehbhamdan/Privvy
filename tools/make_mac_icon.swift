// Draws the Mac app icon set: the iPhone icon's green tile and serif "F", on the macOS icon grid (an 824 pt rounded
// square inside a 1024 canvas, with a soft shadow), at every size the asset catalog needs.
// Run: swift tools/make_mac_icon.swift MoneyMac/Resources/Assets.xcassets/AppIcon.appiconset
import AppKit

let outDir = URL(fileURLWithPath: CommandLine.arguments[1])

func render(pixels: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let k = CGFloat(pixels) / 1024
    let ctx = NSGraphicsContext.current!.cgContext
    ctx.scaleBy(x: k, y: k)

    let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
    let path = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)

    // Shadow under the tile.
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10), blur: 24, color: NSColor.black.withAlphaComponent(0.28).cgColor)
    ctx.addPath(path)
    ctx.setFillColor(NSColor(srgbRed: 0x48/255, green: 0x72/255, blue: 0x65/255, alpha: 1).cgColor)
    ctx.fillPath()
    ctx.restoreGState()

    // Tile: the accent green, a touch lighter at the top.
    ctx.saveGState()
    ctx.addPath(path)
    ctx.clip()
    let top = NSColor(srgbRed: 0x55/255, green: 0x82/255, blue: 0x74/255, alpha: 1).cgColor
    let bottom = NSColor(srgbRed: 0x3F/255, green: 0x66/255, blue: 0x5A/255, alpha: 1).cgColor
    let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: [top, bottom] as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: 924), end: CGPoint(x: 512, y: 100), options: [])
    // A faint inner edge so the tile reads on dark and light Docks.
    ctx.addPath(path)
    ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.10).cgColor)
    ctx.setLineWidth(6)
    ctx.strokePath()
    ctx.restoreGState()

    // The serif F, in the page color.
    let font = NSFont(descriptor: NSFont.systemFont(ofSize: 500, weight: .medium).fontDescriptor.withDesign(.serif)!, size: 500)!
    let attrs: [NSAttributedString.Key: Any] = [.font: font,
                                                .foregroundColor: NSColor(srgbRed: 0xF7/255, green: 0xF6/255, blue: 0xF5/255, alpha: 1)]
    let s = NSAttributedString(string: "F", attributes: attrs)
    let b = s.size()
    s.draw(at: NSPoint(x: 512 - b.width / 2, y: 512 - b.height / 2 - 8))

    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

var images: [[String: String]] = []
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        let name = "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png"
        try! render(pixels: points * scale).write(to: outDir.appendingPathComponent(name))
        images.append(["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x", "filename": name])
    }
}
let json = try! JSONSerialization.data(withJSONObject: ["images": images, "info": ["author": "xcode", "version": 1]],
                                       options: [.prettyPrinted, .sortedKeys])
try! json.write(to: outDir.appendingPathComponent("Contents.json"))
print("wrote \(images.count) icons")
