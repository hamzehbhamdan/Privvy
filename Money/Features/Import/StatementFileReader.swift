import Foundation
import MoneyCore
import PDFKit
#if os(iOS)
import UIKit
#else
import AppKit
#endif
import Vision

/// Turns a picked file into an `ImportSource`. PDFs with a text layer are read with PDFKit, word by word with
/// positions; scanned pages fall back to Vision text recognition. Everything stays on the phone.
enum StatementFileReader {
    enum ReadError: LocalizedError {
        case unreadable, empty, unsupported, tooLarge
        var errorDescription: String? {
            switch self {
            case .unreadable: "Couldn't open that file."
            case .empty: "That file has no text the app can read."
            case .unsupported: "Pick a PDF or CSV statement."
            case .tooLarge: "That file is too big to import. Try one statement at a time."
            }
        }
    }

    struct Loaded {
        var source: ImportSource
        var data: Data
        var fileName: String
        /// Kept for showing where a row came from on the page.
        var document: PDFDocument?
    }

    /// Limits that keep a single file's totals far from overflow and its parsing quick.
    static let maxBytes = 25 * 1024 * 1024
    static let maxRows = 50_000

    /// `@concurrent`: the file read and PDF open run off the main actor.
    @concurrent static func read(_ url: URL) async throws -> Loaded {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= maxBytes else {
            throw ReadError.tooLarge
        }
        guard let data = try? Data(contentsOf: url) else { throw ReadError.unreadable }
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        if ext == "pdf" || data.starts(with: Array("%PDF".utf8)) {
            guard let doc = PDFDocument(data: data) else { throw ReadError.unreadable }
            // PDFDocument isn't Sendable: the background reader opens its own copy.
            let lines = await Task.detached(priority: .userInitiated) { () -> [TextLine] in
                guard let copy = PDFDocument(data: data) else { return [] }
                return pdfLines(copy)
            }.value
            guard !lines.isEmpty else { throw ReadError.empty }
            guard lines.count <= maxRows else { throw ReadError.tooLarge }
            return Loaded(source: .pdf(lines: lines), data: data, fileName: name, document: doc)
        }
        if ["csv", "txt", "tsv"].contains(ext) || ext.isEmpty {
            guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else {
                throw ReadError.unreadable
            }
            let rows = CSVParser.parse(text)
            guard rows.count > 1 else { throw ReadError.empty }
            guard rows.count <= maxRows else { throw ReadError.tooLarge }
            return Loaded(source: .csv(rows: rows), data: data, fileName: name, document: nil)
        }
        throw ReadError.unsupported
    }

    // MARK: PDF

    /// Every page's words with positions, grouped into visual lines. Pages without a text layer go through OCR.
    nonisolated static func pdfLines(_ doc: PDFDocument) -> [TextLine] {
        var out: [TextLine] = []
        for index in 0..<doc.pageCount {
            guard let page = doc.page(at: index) else { continue }
            let text = page.string ?? ""
            let lines = text.trimmingCharacters(in: .whitespacesAndNewlines).count > 20
                ? PDFTextLines.lines(page, index: index)
                : ocrLines(page, index: index)
            out += lines
        }
        return out
    }

    /// Scanned page: render it and run Vision, then group recognized words into lines.
    private nonisolated static func ocrLines(_ page: PDFPage, index: Int) -> [TextLine] {
        let bounds = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2.5
        let size = CGSize(width: bounds.width * scale, height: bounds.height * scale)
        let image = page.thumbnail(of: size, for: .mediaBox)
        guard let cg = image.bitmap else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cg).perform([request])
        var words: [(y: Double, word: TextWord)] = []
        for obs in request.results ?? [] {
            guard let cand = obs.topCandidates(1).first else { continue }
            let string = cand.string
            var idx = string.startIndex
            while idx < string.endIndex {
                guard let wordStart = string[idx...].firstIndex(where: { !$0.isWhitespace }) else { break }
                let wordEnd = string[wordStart...].firstIndex(where: \.isWhitespace) ?? string.endIndex
                if let box = try? cand.boundingBox(for: wordStart..<wordEnd)?.boundingBox {
                    words.append((1 - Double(box.midY), TextWord(text: String(string[wordStart..<wordEnd]),
                                                                  x: Double(box.minX), width: Double(box.width))))
                }
                idx = wordEnd
            }
        }
        let tolerance = 0.006
        var lines: [(y: Double, words: [TextWord])] = []
        for w in words.sorted(by: { $0.y < $1.y }) {
            if let last = lines.last, abs(last.y - w.y) <= tolerance {
                lines[lines.count - 1].words.append(w.word)
            } else {
                lines.append((w.y, [w.word]))
            }
        }
        return lines.map { TextLine(page: index, y: $0.y, words: $0.words.sorted { $0.x < $1.x }) }
    }

    /// A strip of the page around a line, for showing where a row came from.
    @MainActor
    static func snippet(_ doc: PDFDocument, page: Int, y: Double, width: CGFloat = 900) -> PlatformImage? {
        guard let p = doc.page(at: page) else { return nil }
        let b = p.bounds(for: .mediaBox)
        let scale = width / b.width
        let full = p.thumbnail(of: CGSize(width: b.width * scale, height: b.height * scale), for: .mediaBox)
        #if os(iOS)
        let pixelScale = full.scale
        let source = full.cgImage
        #else
        let source = full.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let pixelScale = source.map { CGFloat($0.height) / max(full.size.height, 1) } ?? 1
        #endif
        let bandHeight = full.size.height * 0.07
        let top = max(0, min(full.size.height - bandHeight, full.size.height * y - bandHeight / 2))
        let rect = CGRect(x: 0, y: top * pixelScale, width: full.size.width * pixelScale, height: bandHeight * pixelScale)
        guard let cropped = source?.cropping(to: rect) else { return nil }
        #if os(iOS)
        return UIImage(cgImage: cropped, scale: pixelScale, orientation: .up)
        #else
        return NSImage(cgImage: cropped, size: CGSize(width: rect.width / pixelScale, height: rect.height / pixelScale))
        #endif
    }
}
