import SwiftUI

/// Design tokens (spec section 10). Light theme only for now.
enum Theme {
    static let page = Color(hex: 0xF7F6F5)
    static let card = Color.white
    static let fill = Color(hex: 0xF2F1EF)
    static let line = Color(hex: 0xECEAE7)
    static let control = Color(hex: 0xDCD9D5)
    static let ink = Color(hex: 0x292C33)
    static let muted = Color(hex: 0x6E7179)
    /// Decoration only: too light for text.
    static let faint = Color(hex: 0x9FA1A6)
    static let accent = Color(hex: 0x487265)
    static let accentSoft = Color(hex: 0xEBF1EE)
    /// Over budget and debt only.
    static let rust = Color(hex: 0xB4452F)
    static let rustSoft = Color(hex: 0xF6E6E2)
    static let amber = Color(hex: 0x8F5F12)
    static let amberSoft = Color(hex: 0xF6EEDD)
    static let spend = Color(hex: 0x8B909A)

    #if os(macOS)
    static let cardRadius: CGFloat = 16
    #else
    static let cardRadius: CGFloat = 20
    #endif
    static let gap: CGFloat = 16

    /// Muted category palette.
    static let palette: [Color] = [0x4F5D6B, 0xB06A4A, 0x6B8A3E, 0xA47722, 0x7A6AA6, 0x2F7C78,
                                   0xA2526E, 0x4C7FAE, 0x8A5A9E, 0x7A8591, 0x4F8F6A, 0x8B867E].map { Color(hex: $0) }
}

extension Color {
    init(hex: UInt32, opacity: Double = 1) {
        self.init(.sRGB,
                  red: Double((hex >> 16) & 0xFF) / 255,
                  green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255,
                  opacity: opacity)
    }

    /// "#RRGGBB" → Color. Falls back to faint gray.
    init(hexString: String) {
        let s = hexString.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        self.init(hex: UInt32(s, radix: 16) ?? 0x9FA1A6)
    }
}

enum Typography {
    /// Screen titles and the wordmark. Uses the system serif (New York) until Newsreader is bundled.
    static func title(_ size: CGFloat = 30) -> Font {
        .system(size: size, weight: .medium, design: .serif)
    }

    #if os(macOS)
    // A step smaller than the iPhone: Mac text is read closer, with a pointer, and cards sit side by side.
    static let cardTitle = Font.system(size: 15, weight: .semibold)
    static let big = Font.system(size: 30, weight: .semibold).monospacedDigit()
    static let mid = Font.system(size: 19, weight: .semibold).monospacedDigit()
    static let body = Font.system(size: 13.5)
    static let sub = Font.system(size: 12.5)
    static let tiny = Font.system(size: 11.5)
    static let amount = Font.system(size: 13.5, weight: .semibold).monospacedDigit()
    #else
    static let cardTitle = Font.system(size: 16, weight: .semibold)
    static let big = Font.system(size: 30, weight: .semibold).monospacedDigit()
    static let mid = Font.system(size: 20, weight: .semibold).monospacedDigit()
    static let body = Font.system(size: 15)
    static let sub = Font.system(size: 13.5)
    static let tiny = Font.system(size: 12)
    static let amount = Font.system(size: 15, weight: .semibold).monospacedDigit()
    #endif
}
