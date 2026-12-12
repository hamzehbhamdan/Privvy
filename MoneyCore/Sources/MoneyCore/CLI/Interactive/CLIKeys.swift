// Raw terminal bytes to keys. Pure: the session feeds it what it reads and calls `flush(quiet:)` after 50 ms of quiet,
// and again after `pasteQuiet` while a paste is open.
import Foundation

public enum CLIKey: Equatable, Sendable {
    case char(Character), paste(String)
    case enter, tab, backTab, backspace, delete, escape
    case up, down, left, right, wordLeft, wordRight, home, end, pageUp, pageDown
    /// 0x01–0x1A other than tab, enter (0x0A, 0x0D) and backspace (0x08): "a"…"z".
    case ctrl(Character)
}

public struct CLIKeyDecoder: Sendable {
    private var buffer: [UInt8] = []
    private var inPaste = false
    /// The open paste's bytes so far, never more than `pasteCap`. While a paste is open, `buffer` holds only what
    /// might be the start of its end marker, so each read is scanned once.
    private var pasted: [UInt8] = []

    /// The most of one paste that is kept. A paste whose end marker doesn't come (or comes after this many bytes)
    /// keeps its first `pasteCap` bytes, cut at a whole character; the rest is dropped as it arrives.
    public static let pasteCap = 64 * 1024
    /// A paste that gets no bytes for this long ends with what came: its end marker isn't coming (or a stray
    /// `ESC[200~` began it), and keys, Ctrl-C included, must work again.
    public static let pasteQuiet: Duration = .seconds(2)

    /// A paste has begun and its end marker hasn't come.
    public var isPasting: Bool { inPaste }

    private static let esc: UInt8 = 0x1B
    private static let pasteEnd: [UInt8] = [0x1B, 0x5B, 0x32, 0x30, 0x31, 0x7E]   // ESC [ 2 0 1 ~

    public init() {}

    /// Decodes what it can; an incomplete sequence waits for the next feed.
    public mutating func feed(_ bytes: [UInt8]) -> [CLIKey] {
        buffer.append(contentsOf: bytes)
        var keys: [CLIKey] = []
        var i = 0
        while i < buffer.count {
            if inPaste {
                guard let end = Self.find(Self.pasteEnd, in: buffer, from: i) else {
                    // No end yet: keep back only what could begin the end marker; the rest is pasted text.
                    let held = Self.markerStart(in: buffer, from: i)
                    takePasted(buffer[i ..< buffer.count - held])
                    i = buffer.count - held
                    break
                }
                takePasted(buffer[i ..< end])
                keys.append(.paste(Self.wholeCharacters(pasted)))
                pasted = []
                i = end + Self.pasteEnd.count
                inPaste = false
                continue
            }
            switch decodeOne(at: i) {
            case .need: buffer.removeSubrange(0 ..< i); return keys
            case .drop(let n): i += n
            case .key(let k, let n): keys.append(k); i += n
            case .pasteStart(let n): inPaste = true; i += n
            }
        }
        buffer.removeSubrange(0 ..< i)
        return keys
    }

    /// After `quiet` with no bytes: a lone ESC is the Escape key; any other half-sequence is dropped. An open paste
    /// isn't ended by a short quiet, since a long paste can pause; after `pasteQuiet` it ends with what came, the
    /// bytes held back as a possible end marker included.
    public mutating func flush(quiet: Duration) -> [CLIKey] {
        if inPaste {
            guard quiet >= Self.pasteQuiet else { return [] }
            takePasted(buffer[...])
            buffer.removeAll()
            inPaste = false
            defer { pasted = [] }
            return [.paste(Self.wholeCharacters(pasted))]
        }
        defer { buffer.removeAll() }
        return buffer == [Self.esc] ? [.escape] : []
    }

    private enum Step {
        case need, drop(Int), key(CLIKey, Int), pasteStart(Int)
    }

    private func decodeOne(at i: Int) -> Step {
        let b = buffer[i]
        switch b {
        case 0x0D, 0x0A: return .key(.enter, 1)
        case 0x09: return .key(.tab, 1)
        case 0x08, 0x7F: return .key(.backspace, 1)
        case Self.esc: return decodeEscape(at: i)
        case 0x01 ... 0x1A:
            return .key(.ctrl(Character(UnicodeScalar(b + 0x60))), 1)
        case 0x20 ... 0x7E: return .key(.char(Character(UnicodeScalar(b))), 1)
        case 0xC2 ... 0xF4: return decodeUTF8(at: i)
        default: return .drop(1)   // other control bytes, stray continuation bytes, invalid leads
        }
    }

    private func decodeUTF8(at i: Int) -> Step {
        let b = buffer[i]
        let length = b < 0xE0 ? 2 : (b < 0xF0 ? 3 : 4)
        let available = min(length, buffer.count - i)
        for k in 1 ..< available where buffer[i + k] & 0xC0 != 0x80 { return .drop(1) }
        if available < length { return .need }
        guard let s = String(bytes: buffer[i ..< i + length], encoding: .utf8), let c = s.first else { return .drop(1) }
        return .key(.char(c), length)
    }

    private func decodeEscape(at i: Int) -> Step {
        guard i + 1 < buffer.count else { return .need }
        switch buffer[i + 1] {
        case 0x5B: return decodeCSI(at: i)
        case 0x4F:
            guard i + 2 < buffer.count else { return .need }
            switch buffer[i + 2] {
            case 0x41: return .key(.up, 3)
            case 0x42: return .key(.down, 3)
            case 0x43: return .key(.right, 3)
            case 0x44: return .key(.left, 3)
            case 0x48: return .key(.home, 3)
            case 0x46: return .key(.end, 3)
            default: return .drop(3)
            }
        case 0x62: return .key(.wordLeft, 2)
        case 0x66: return .key(.wordRight, 2)
        case Self.esc: return .drop(1)
        default: return .drop(2)
        }
    }

    private func decodeCSI(at i: Int) -> Step {
        var j = i + 2
        while j < buffer.count, !(0x40 ... 0x7E).contains(buffer[j]) {
            // Parameter and intermediate bytes only; anything else means a broken sequence.
            guard (0x20 ... 0x3F).contains(buffer[j]) else { return .drop(j - i) }
            j += 1
        }
        guard j < buffer.count else { return .need }
        let params = String(decoding: buffer[i + 2 ..< j], as: UTF8.self)
        let length = j - i + 1
        switch buffer[j] {
        case 0x41: return params.isEmpty || params.hasPrefix("1;") ? .key(.up, length) : .drop(length)
        case 0x42: return params.isEmpty || params.hasPrefix("1;") ? .key(.down, length) : .drop(length)
        case 0x43: return arrow(params, plain: .right, word: .wordRight, length)
        case 0x44: return arrow(params, plain: .left, word: .wordLeft, length)
        case 0x48: return .key(.home, length)
        case 0x46: return .key(.end, length)
        case 0x5A: return .key(.backTab, length)
        case 0x7E:
            switch params {
            case "1", "7": return .key(.home, length)
            case "4", "8": return .key(.end, length)
            case "3": return .key(.delete, length)
            case "5": return .key(.pageUp, length)
            case "6": return .key(.pageDown, length)
            case "200": return .pasteStart(length)
            default: return .drop(length)
            }
        default: return .drop(length)
        }
    }

    /// Left/right: plain, or with Alt (`;3`) or Ctrl (`;5`) as a word move.
    private func arrow(_ params: String, plain: CLIKey, word: CLIKey, _ length: Int) -> Step {
        if params.isEmpty { return .key(plain, length) }
        if params == "1;3" || params == "1;5" { return .key(word, length) }
        return .drop(length)
    }

    /// Adds to the open paste what fits under the cap; the rest is dropped.
    private mutating func takePasted(_ bytes: ArraySlice<UInt8>) {
        let room = Self.pasteCap - pasted.count
        if room > 0 { pasted.append(contentsOf: bytes.prefix(room)) }
    }

    /// How many bytes at the end of `buffer` (from `start` on) could be the first part of the paste end marker.
    private static func markerStart(in buffer: [UInt8], from start: Int) -> Int {
        var n = min(pasteEnd.count - 1, buffer.count - start)
        while n > 0, !buffer[(buffer.count - n)...].elementsEqual(pasteEnd.prefix(n)) { n -= 1 }
        return n
    }

    /// The pasted bytes as text, leaving out a character the cap cut short at the end.
    private static func wholeCharacters(_ bytes: [UInt8]) -> String {
        var end = bytes.count
        var lead = end - 1
        while lead >= 0, end - lead < 4, bytes[lead] & 0xC0 == 0x80 { lead -= 1 }
        if lead >= 0, bytes[lead] >= 0xC0 {
            let length = bytes[lead] >= 0xF0 ? 4 : (bytes[lead] >= 0xE0 ? 3 : 2)
            if end - lead < length { end = lead }
        }
        return String(decoding: bytes[..<end], as: UTF8.self)
    }

    private static func find(_ needle: [UInt8], in hay: [UInt8], from start: Int) -> Int? {
        guard hay.count - start >= needle.count else { return nil }
        var i = start
        while i <= hay.count - needle.count {
            if hay[i] == needle[0], hay[i ..< i + needle.count].elementsEqual(needle) { return i }
            i += 1
        }
        return nil
    }
}
