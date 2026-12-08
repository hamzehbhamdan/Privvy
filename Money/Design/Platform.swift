import SwiftUI
#if os(iOS)
import UIKit
typealias PlatformImage = UIImage
#else
import AppKit
typealias PlatformImage = NSImage
#endif

// The iPhone and Mac apps share these screens. iPhone-only modifiers go through here, so a shared file reads the
// same on both and the Mac simply skips what it has no use for (keyboards, navigation bar styles).

enum TextCaps { case never, words, characters }
enum Keypad { case decimal, number }

extension View {
    /// Small centered title in a pushed screen or sheet (iPhone). The Mac shows titles in the window toolbar.
    @ViewBuilder func inlineTitle() -> some View {
        #if os(iOS)
        navigationBarTitleDisplayMode(.inline)
        #else
        self
        #endif
    }

    /// Large title that shrinks into the bar as the page scrolls (iPhone).
    @ViewBuilder func largeInlineTitle() -> some View {
        #if os(iOS)
        toolbarTitleDisplayMode(.inlineLarge)
        #else
        self
        #endif
    }

    /// A long picker: its own pushed list on iPhone, a pop-up menu on Mac.
    @ViewBuilder func longPickerStyle() -> some View {
        #if os(iOS)
        pickerStyle(.navigationLink)
        #else
        pickerStyle(.menu)
        #endif
    }

    @ViewBuilder func autocaps(_ caps: TextCaps) -> some View {
        #if os(iOS)
        switch caps {
        case .never: textInputAutocapitalization(.never)
        case .words: textInputAutocapitalization(.words)
        case .characters: textInputAutocapitalization(.characters)
        }
        #else
        self
        #endif
    }

    @ViewBuilder func keypad(_ pad: Keypad) -> some View {
        #if os(iOS)
        switch pad {
        case .decimal: keyboardType(.decimalPad)
        case .number: keyboardType(.numberPad)
        }
        #else
        self
        #endif
    }
}

extension ToolbarItemPlacement {
    /// Trailing end of the navigation bar on iPhone; the window toolbar's action area on Mac.
    static var barTrailing: ToolbarItemPlacement {
        #if os(iOS)
        .topBarTrailing
        #else
        .automatic
        #endif
    }

    static var barLeading: ToolbarItemPlacement {
        #if os(iOS)
        .topBarLeading
        #else
        .navigation
        #endif
    }
}

extension PlatformImage {
    /// The bitmap behind the image, for Vision and cropping.
    var bitmap: CGImage? {
        #if os(iOS)
        cgImage
        #else
        cgImage(forProposedRect: nil, context: nil, hints: nil)
        #endif
    }
}

extension Image {
    init(platformImage: PlatformImage) {
        #if os(iOS)
        self.init(uiImage: platformImage)
        #else
        self.init(nsImage: platformImage)
        #endif
    }
}

enum PlatformLinks {
    /// The system's notification settings for this app.
    static var notificationSettings: URL? {
        #if os(iOS)
        URL(string: UIApplication.openNotificationSettingsURLString)
        #else
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")
        #endif
    }
}

enum Device {
    /// "phone" or "Mac", for sentences like "Your data stays on this phone."
    static var noun: String {
        #if os(iOS)
        "phone"
        #else
        "Mac"
        #endif
    }

    /// "tap" or "click", for instructions in the middle of a sentence.
    static var tap: String {
        #if os(iOS)
        "tap"
        #else
        "click"
        #endif
    }

    /// "Tap" or "Click", to start a sentence.
    static var Tap: String { tap.capitalized }

    /// "iPhone" or "Mac", where the sentence names the device.
    static var model: String {
        #if os(iOS)
        "iPhone"
        #else
        "Mac"
        #endif
    }

    #if os(iOS)
    static let isMac = false
    #else
    static let isMac = true
    #endif
}

extension View {
    /// A sheet on the Mac gets a sensible size (a Mac sheet otherwise shrinks to its content). No effect on iPhone,
    /// where sheets fill the screen.
    func macSheet(width: CGFloat, height: CGFloat) -> some View {
        #if os(macOS)
        frame(minWidth: width, idealWidth: width, minHeight: height * 0.7, idealHeight: height)
        #else
        self
        #endif
    }
}

extension View {
    /// A menu written into a card (a link-like label or an ellipsis). The Mac would otherwise draw it as a bordered
    /// pop-up button with a second chevron. No effect on iPhone.
    func inlineMenu(indicator: Bool = false) -> some View {
        #if os(macOS)
        menuStyle(.button).buttonStyle(.borderless).menuIndicator(indicator ? .visible : .hidden).fixedSize()
        #else
        self
        #endif
    }
}
