// Draws the Privvy app icons: a cream ribbon loop on a deep green tile. One drawing makes all three sets:
//   - the iPhone icon (a full 1024 px square; iOS rounds the corners),
//   - the Mac icon set (an 824 pt rounded square inside a 1024 canvas, with a soft shadow, at every size),
//   - the README's and website's icon (.github/images/icon.png and website/images/icon.png, the same 512 px square;
//     the website rounds its corners).
// Run from the repo root: swift tools/make_icon.swift
// The ribbon's shape was measured from the logo artwork; its numbers are in mark units (about 280 wide, centered on
// 0,0, y down), and the tile is 461.5 mark units wide, as in the artwork.
import AppKit

let root = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)

func rgb(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

let paper = rgb(0xF7F1E6)  // the ribbon's front
let tileTop = rgb(0x5E8574), tileMiddle = rgb(0x436B5B), tileBottom = rgb(0x33594A)

// The outer edge: six straight edges, measured from the artwork (it isn't quite symmetric), rounded at every corner.
func line(_ slope: CGFloat, _ offset: CGFloat) -> (CGFloat, CGFloat) { (slope, offset) }  // y = slope * x + offset
func meet(_ a: (CGFloat, CGFloat), _ b: (CGFloat, CGFloat)) -> CGPoint {
    let x = (b.1 - a.1) / (a.0 - b.0)
    return CGPoint(x: x, y: a.0 * x + a.1)
}
let upperLeft = line(-0.4694, -133.5), upperRight = line(0.653, -174.45)
let lowerRight = line(-0.473, 135.69), lowerLeft = line(0.5462, 152.56)
let left: CGFloat = -139.9, right: CGFloat = 142
let outer = [meet(upperLeft, upperRight),
             CGPoint(x: right, y: upperRight.0 * right + upperRight.1),
             CGPoint(x: right, y: lowerRight.0 * right + lowerRight.1),
             meet(lowerRight, lowerLeft),
             CGPoint(x: left, y: lowerLeft.0 * left + lowerLeft.1),
             CGPoint(x: left, y: upperLeft.0 * left + upperLeft.1)]
let outerRadii: [CGFloat] = [66, 58, 60, 68, 58, 68]

// The opening: a parallelogram with upright sides, its top and bottom falling about 1 in 2.
let holeTop = line(-0.4924, -48.93), holeBottom = line(-0.4699, 51.5), holeSide: CGFloat = 87.3
let hole = [CGPoint(x: -holeSide, y: holeTop.0 * -holeSide + holeTop.1),
            CGPoint(x: holeSide, y: holeTop.0 * holeSide + holeTop.1),
            CGPoint(x: holeSide, y: holeBottom.0 * holeSide + holeBottom.1),
            CGPoint(x: -holeSide, y: holeBottom.0 * -holeSide + holeBottom.1)]
let holeRadii: [CGFloat] = [2, 2, 14, 2]

func roundedPolygon(_ points: [CGPoint], _ radii: [CGFloat], into path: CGMutablePath) {
    let last = points[points.count - 1], first = points[0]
    path.move(to: CGPoint(x: (last.x + first.x) / 2, y: (last.y + first.y) / 2))
    for i in points.indices {
        path.addArc(tangent1End: points[i], tangent2End: points[(i + 1) % points.count], radius: radii[i])
    }
    path.closeSubpath()
}

// The two folds: where the ribbon's top run turns over, its edge curves from the opening's top corners out to the
// sides, and the ribbon's back shows below, shaded.
struct Fold {
    let edge: CGMutablePath    // the turned-over edge
    let shade: CGMutablePath   // the back of the ribbon below it (clipped to the ribbon when drawn)
    let from: CGPoint, to: CGPoint, dark: CGColor
}
func fold(start: CGPoint, c1: CGPoint, c2: CGPoint, end: CGPoint, outward: CGFloat,
          from: CGPoint, to: CGPoint, dark: UInt32) -> Fold {
    let edge = CGMutablePath()
    edge.move(to: start)
    edge.addCurve(to: end, control1: c1, control2: c2)
    let shade = CGMutablePath()
    shade.move(to: start)
    shade.addCurve(to: end, control1: c1, control2: c2)
    shade.addLine(to: CGPoint(x: end.x + outward, y: end.y))
    shade.addLine(to: CGPoint(x: end.x + outward, y: 200))
    shade.addLine(to: CGPoint(x: start.x, y: 200))
    shade.closeSubpath()
    return Fold(edge: edge, shade: shade, from: from, to: to, dark: rgb(dark))
}
let folds = [
    fold(start: hole[1], c1: CGPoint(x: 107.3, y: -101.8), c2: CGPoint(x: right, y: -86), end: CGPoint(x: right, y: -68),
         outward: 30, from: CGPoint(x: 112, y: -95), to: CGPoint(x: 116, y: 40), dark: 0xE4DDD0),
    fold(start: hole[0], c1: CGPoint(x: -112.3, y: 6.37), c2: CGPoint(x: left, y: 24), end: CGPoint(x: left, y: 49),
         outward: -30, from: CGPoint(x: -100, y: -5), to: CGPoint(x: -128, y: 105), dark: 0xDCD5C9),
]

func drawMark(_ ctx: CGContext) {
    let ribbon = CGMutablePath()
    roundedPolygon(outer, outerRadii, into: ribbon)
    roundedPolygon(hole, holeRadii, into: ribbon)
    ctx.addPath(ribbon)
    ctx.setFillColor(paper)
    ctx.fillPath(using: .evenOdd)
    for f in folds {
        ctx.saveGState()
        ctx.addPath(ribbon)
        ctx.clip(using: .evenOdd)
        ctx.addPath(f.shade)
        ctx.clip()
        let shade = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [f.dark, paper] as CFArray,
                               locations: [0, 1])!
        ctx.drawLinearGradient(shade, start: f.from, end: f.to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        // The turned edge's soft shadow on the back below it.
        for (width, alpha) in [(16.0, 0.035), (10.0, 0.045), (5.0, 0.06)] as [(CGFloat, CGFloat)] {
            ctx.addPath(f.edge)
            ctx.setStrokeColor(rgb(0x000000, alpha))
            ctx.setLineWidth(width)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

func tileGradient(_ ctx: CGContext, top: CGFloat, bottom: CGFloat) {
    let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
                              colors: [tileTop, tileMiddle, tileBottom] as CFArray, locations: [0, 0.5, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 512, y: top), end: CGPoint(x: 512, y: bottom), options: [])
}

// Renders a square PNG of `pixels`, drawing in a 1024 canvas with y down.
func render(pixels: Int, draw: (CGContext, CGFloat) -> Void) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels, bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                               bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let ctx = NSGraphicsContext.current!.cgContext
    let k = CGFloat(pixels) / 1024
    ctx.scaleBy(x: k, y: k)
    ctx.translateBy(x: 0, y: 1024)
    ctx.scaleBy(x: 1, y: -1)
    draw(ctx, k)
    NSGraphicsContext.restoreGraphicsState()
    return rep.representation(using: .png, properties: [:])!
}

// The iPhone (and README and website) icon: the tile fills the square.
func squareIcon(_ ctx: CGContext, _ k: CGFloat) {
    tileGradient(ctx, top: 0, bottom: 1024)
    ctx.translateBy(x: 512, y: 512 + 1024 / 461.5)
    ctx.scaleBy(x: 1024 / 461.5, y: 1024 / 461.5)
    drawMark(ctx)
}

// The Mac icon: the macOS grid's 824 pt rounded square, with a shadow below it.
func macIcon(_ ctx: CGContext, _ k: CGFloat) {
    let tile = CGPath(roundedRect: CGRect(x: 100, y: 100, width: 824, height: 824), cornerWidth: 185,
                      cornerHeight: 185, transform: nil)
    ctx.saveGState()
    ctx.setShadow(offset: CGSize(width: 0, height: -10 * k), blur: 24 * k, color: rgb(0x000000, 0.28))
    ctx.addPath(tile)
    ctx.setFillColor(tileMiddle)
    ctx.fillPath()
    ctx.restoreGState()
    ctx.saveGState()
    ctx.addPath(tile)
    ctx.clip()
    tileGradient(ctx, top: 100, bottom: 924)
    // A faint inner edge so the tile reads on dark and light Docks.
    ctx.addPath(tile)
    ctx.setStrokeColor(rgb(0xFFFFFF, 0.10))
    ctx.setLineWidth(6)
    ctx.strokePath()
    ctx.restoreGState()
    ctx.translateBy(x: 512, y: 512 + 824 / 461.5)
    ctx.scaleBy(x: 824 / 461.5, y: 824 / 461.5)
    drawMark(ctx)
}

func write(_ data: Data, _ path: String) {
    try! data.write(to: root.appendingPathComponent(path))
}

let only = CommandLine.arguments.dropFirst().first  // optional: a single PNG path for a 1024 preview of the iPhone icon
if let only {
    try! render(pixels: 1024, draw: squareIcon).write(to: URL(fileURLWithPath: only))
    exit(0)
}

write(render(pixels: 1024, draw: squareIcon), "Money/Resources/Assets.xcassets/AppIcon.appiconset/icon-1024.png")
write(render(pixels: 512, draw: squareIcon), ".github/images/icon.png")
write(render(pixels: 512, draw: squareIcon), "website/images/icon.png")
let macSet = "MoneyMac/Resources/Assets.xcassets/AppIcon.appiconset/"
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        write(render(pixels: points * scale, draw: macIcon), macSet + "icon_\(points)x\(points)\(scale == 2 ? "@2x" : "").png")
    }
}
print("Wrote the iPhone icon, the Mac icon set, .github/images/icon.png and website/images/icon.png")
