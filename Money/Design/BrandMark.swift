import SwiftUI

/// The Privvy mark: the app icon's cream ribbon loop on its green tile, drawn in code so the lock screen, the Mac
/// sidebar and the widgets show it sharp at any size. The numbers are the icon's (tools/make_icon.swift draws the icon
/// from the same shape, with the folds' shading that small sizes don't need).
struct BrandMark: View {
    var size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)
            .fill(LinearGradient(colors: [Color(hex: 0x5E8574), Color(hex: 0x436B5B), Color(hex: 0x33594A)],
                                 startPoint: .top, endPoint: .bottom))
            .overlay(BrandRibbon().fill(Color(hex: 0xF7F1E6), style: FillStyle(eoFill: true)))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

/// The ribbon alone: its outer edge and the opening, in a square the size of the icon's tile.
struct BrandRibbon: Shape {
    // In mark units: the tile is 461.5 wide, centered on 0,0, y down; the ribbon sits one unit below center.
    private static let outer: [(CGFloat, CGFloat, CGFloat)] = [  // x, y, corner radius
        (36.484, -150.626, 66), (142, -81.724, 58), (142, 68.524, 60),
        (-16.552, 143.519, 68), (-139.9, 76.147, 58), (-139.9, -67.831, 68),
    ]
    private static let opening: [(CGFloat, CGFloat, CGFloat)] = [
        (-87.3, -5.943, 2), (87.3, -91.917, 2), (87.3, 10.478, 14), (-87.3, 92.522, 2),
    ]

    func path(in rect: CGRect) -> Path {
        let k = min(rect.width, rect.height) / 461.5
        let place = CGAffineTransform(translationX: rect.midX, y: rect.midY + k).scaledBy(x: k, y: k)
        var path = Path()
        for corners in [Self.outer, Self.opening] {
            let points = corners.map { CGPoint(x: $0.0, y: $0.1) }
            let last = points[points.count - 1]
            path.move(to: CGPoint(x: (last.x + points[0].x) / 2, y: (last.y + points[0].y) / 2))
            for i in points.indices {
                path.addArc(tangent1End: points[i], tangent2End: points[(i + 1) % points.count], radius: corners[i].2)
            }
            path.closeSubpath()
        }
        return path.applying(place)
    }
}
