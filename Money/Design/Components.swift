import SwiftUI

/// White card with a 20 pt radius, soft shadow, title row and an optional "?" explanation.
struct Card<Content: View, Trailing: View>: View {
    let title: String
    var subtitleWarning: String? = nil
    var info: String? = nil
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content
    @State private var showInfo = false

    init(_ title: String, warning: String? = nil, info: String? = nil,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.subtitleWarning = warning
        self.info = info
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title).font(Typography.cardTitle).foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                if let subtitleWarning {
                    Text("· \(subtitleWarning)").font(Typography.sub).foregroundStyle(Theme.muted)
                }
                if info != nil {
                    Button {
                        withAnimation(.snappy) { showInfo.toggle() }
                    } label: {
                        Text("?")
                            .font(.system(size: 11, weight: .semibold))
                            .frame(width: 18, height: 18)
                            .foregroundStyle(showInfo ? Theme.accent : Theme.muted)
                            .overlay(Circle().stroke(showInfo ? Theme.accent : Theme.control, lineWidth: 1.5))
                            // 44 pt to tap, without changing how it looks or the room it takes.
                            .padding(13)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(-13)
                    .accessibilityLabel("About \(title)")
                }
                Spacer(minLength: 0)
                trailing()
            }
            if showInfo, let info {
                Text(info)
                    .font(Typography.sub)
                    .foregroundStyle(Theme.muted)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.fill, in: .rect(cornerRadius: 12))
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            content()
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.card, in: .rect(cornerRadius: Theme.cardRadius))
        .overlay(RoundedRectangle(cornerRadius: Theme.cardRadius).stroke(Theme.ink.opacity(0.05)))
        .shadow(color: Theme.ink.opacity(0.04), radius: 10, y: 4)
    }
}

/// Soft pill status tag with a colored dot.
struct StatusTag: View {
    enum Tone { case good, warn, bad, neutral }
    let text: String
    var tone: Tone = .neutral

    var body: some View {
        HStack(spacing: 5) {
            if tone != .neutral { Circle().frame(width: 7, height: 7) }
            Text(text).font(.system(size: 12.5, weight: .medium))
        }
        .padding(.horizontal, 10)
        .frame(height: 24)
        .foregroundStyle(fg)
        .background(bg, in: .capsule)
    }

    private var fg: Color {
        switch tone {
        case .good: Theme.accent
        case .warn: Theme.amber
        case .bad: Theme.rust
        case .neutral: Theme.muted
        }
    }

    private var bg: Color {
        switch tone {
        case .good: Theme.accentSoft
        case .warn: Theme.amberSoft
        case .bad: Theme.rustSoft
        case .neutral: Theme.fill
        }
    }
}

/// Segmented control on a fill track (spec section 10).
struct SegmentedTrack<Value: Hashable>: View {
    let options: [(Value, String)]
    @Binding var selection: Value

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.0) { value, label in
                Button {
                    withAnimation(.snappy) { selection = value }
                } label: {
                    Text(label)
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .foregroundStyle(selection == value ? Theme.ink : Theme.muted)
                        .background {
                            if selection == value {
                                RoundedRectangle(cornerRadius: 9).fill(Theme.card)
                                    .shadow(color: Theme.ink.opacity(0.14), radius: 1.5, y: 1)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selection == value ? .isSelected : [])
            }
        }
        .padding(3)
        .background(Theme.fill, in: .rect(cornerRadius: 12))
    }
}

/// Pill button: accent filled or ghost.
struct PillButtonStyle: ButtonStyle {
    var ghost = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 14, weight: .medium))
            .padding(.horizontal, 18)
            .frame(height: 38)
            .foregroundStyle(ghost ? Theme.ink : .white)
            .background(ghost ? Theme.card : Theme.accent, in: .capsule)
            .overlay(Capsule().stroke(ghost ? Theme.control : .clear))
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

extension ButtonStyle where Self == PillButtonStyle {
    static var pill: PillButtonStyle { PillButtonStyle() }
    static var pillGhost: PillButtonStyle { PillButtonStyle(ghost: true) }
}

/// Round initial badge for a merchant/account row.
struct InitialDot: View {
    let name: String
    var color: Color = Theme.muted

    var body: some View {
        Text(String(name.first(where: { $0.isLetter || $0.isNumber }) ?? "•").uppercased())
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 34, height: 34)
            .background(Theme.fill, in: .circle)
    }
}

/// A thin horizontal progress bar with an optional lighter "committed" segment.
struct ProgressBar: View {
    let fraction: Double
    var committed: Double = 0
    var color: Color = Theme.accent
    var height: CGFloat = 8

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let f = min(max(fraction, 0), 1)
            let c = min(max(committed, 0), 1 - f)
            HStack(spacing: 0) {
                Rectangle().fill(color).frame(width: w * f)
                Rectangle().fill(color.opacity(0.35)).frame(width: w * c)
                Spacer(minLength: 0)
            }
            .background(Theme.line)
            .clipShape(.capsule)
        }
        .frame(height: height)
    }
}

/// A gray rounded callout box; accent variant for Claude/advisor notes.
struct Callout<Content: View>: View {
    var accent = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        content()
            .font(Typography.sub)
            .foregroundStyle(accent ? Theme.ink : Theme.muted)
            .padding(.horizontal, 14).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(accent ? Theme.accentSoft : Theme.fill, in: .rect(cornerRadius: 14))
    }
}

/// Amber warning box.
struct WarningBox: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(Theme.amber)
            Text(text).font(Typography.sub).foregroundStyle(Theme.ink)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.amberSoft, in: .rect(cornerRadius: 14))
    }
}

/// One line of small text that never cuts mid-word: the first variant that fits is shown, the last one is
/// the fallback and truncates only if even it doesn't fit. List the fullest wording first.
struct FittingText: View {
    let variants: [String]
    var font: Font = Typography.tiny

    init(_ variants: [String], font: Font = Typography.tiny) {
        // Repeats add nothing; an empty list shows nothing.
        var seen = Set<String>()
        self.variants = variants.filter { seen.insert($0).inserted }
        self.font = font
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(Array(variants.enumerated()), id: \.offset) { i, text in
                if i < variants.count - 1 {
                    Text(text).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                } else {
                    Text(text).lineLimit(1)
                }
            }
        }
        .font(font)
        .foregroundStyle(Theme.muted)
    }
}

/// Standard list row: dot, name + subtitle, trailing amount.
struct MoneyRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    /// Shorter wordings of `subtitle`, tried in order when it doesn't fit on one line.
    var shorterSubtitles: [String] = []
    var dotColor: Color = Theme.muted
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            InitialDot(name: title, color: dotColor)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.ink).lineLimit(1)
                if let subtitle {
                    FittingText([subtitle] + shorterSubtitles)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.vertical, 9)
    }
}

/// Section header inside a card (e.g. a date heading in a list).
struct DayHeader: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Theme.muted)
            .padding(.top, 10).padding(.bottom, 2)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Page scaffold: serif title, page background, scrolling stack of cards. On Mac the cards fill two columns
/// (`slot`), under a serif title, with the width capped so lines stay readable on a large display.
struct Page<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if os(macOS)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text(title)
                    .font(Typography.title(30))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                DashboardColumns { content() }
            }
            .frame(maxWidth: 1240, alignment: .leading)
            .padding(.horizontal, 32)
            .padding(.top, 14)
            .padding(.bottom, 40)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.page)
        .navigationTitle(title)
        #else
        ScrollView {
            VStack(alignment: .leading, spacing: Theme.gap) {
                content()
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.bottom, 32)
        }
        .scrollIndicators(.hidden)
        .background(Theme.page.ignoresSafeArea())
        .navigationTitle(title)
        .largeInlineTitle()
        #endif
    }
}

/// A small spinner with a word, for numbers still computing in the background.
struct LoadingRow: View {
    let text: String

    var body: some View {
        HStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(Typography.sub).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
    }
}
