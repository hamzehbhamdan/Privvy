#if canImport(PDFKit)
import Foundation
import PDFKit

/// Words with positions from a PDF page's text layer, grouped into visual lines (y from the top, x and width as
/// fractions of the page width). Scanned pages have no text layer; the app runs OCR for those.
public enum PDFTextLines {
    private struct Glyph { var char: Character; var rect: CGRect }

    /// Characters with their boxes, grouped into lines by vertical position and into words by spaces and gaps.
    public static func lines(_ page: PDFPage, index: Int) -> [TextLine] {
        let bounds = page.bounds(for: .mediaBox)
        guard bounds.width > 0, bounds.height > 0 else { return [] }
        var glyphs: [Glyph] = []
        // Each character comes with its own box. `page.string` can hold extra separators that have no glyph,
        // and `characterBounds(at:)` can drift from it; a one-character selection's string and bounds always agree.
        for i in 0..<page.numberOfCharacters {
            guard let sel = page.selection(for: NSRange(location: i, length: 1)), let ch = sel.string?.first,
                  !ch.isNewline else { continue }
            let r = sel.bounds(for: page)
            if r.isEmpty && !ch.isWhitespace { continue }
            // The index at a line end can select the line's last glyph again; keep it once.
            if let last = glyphs.last, last.char == ch, last.rect == r { continue }
            glyphs.append(Glyph(char: ch, rect: r))
        }
        // Lines: sort by top (PDF y grows upward), cluster glyphs whose mid-y are within half a glyph height.
        let visible = glyphs.filter { !$0.char.isWhitespace }
        guard !visible.isEmpty else { return [] }
        let typicalHeight = visible.map(\.rect.height).sorted()[visible.count / 2]
        var rows: [[Glyph]] = []
        for g in glyphs.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            if g.char.isWhitespace && g.rect.isEmpty { continue }
            if let last = rows.last?.first, abs(last.rect.midY - g.rect.midY) <= max(2, typicalHeight * 0.5) {
                rows[rows.count - 1].append(g)
            } else {
                rows.append([g])
            }
        }
        return rows.compactMap { row in
            let sorted = row.sorted { $0.rect.minX < $1.rect.minX }
            var words: [TextWord] = []
            var current = "", start: CGFloat = 0, end: CGFloat = 0
            func flush() {
                guard !current.isEmpty else { return }
                words.append(TextWord(text: current, x: Double((start - bounds.minX) / bounds.width),
                                      width: Double((end - start) / bounds.width)))
                current = ""
            }
            for g in sorted {
                if g.char.isWhitespace { flush(); continue }
                // A gap wider than about a space ends the word even without a space character.
                if !current.isEmpty && g.rect.minX - end > max(1.5, typicalHeight * 0.3) { flush() }
                if current.isEmpty { start = g.rect.minX }
                current.append(g.char)
                end = g.rect.maxX
            }
            flush()
            guard !words.isEmpty, let y = row.first?.rect.midY else { return nil }
            return TextLine(page: index, y: Double((bounds.maxY - y) / bounds.height), words: words)
        }
    }

}
#endif
