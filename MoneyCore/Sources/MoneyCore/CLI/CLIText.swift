// Text from bank data or the app is never trusted with the terminal: control characters are what drive it.
import Foundation

public enum CLIText {
    /// Every C0 control (except those in `keep`), DEL, every C1 control (U+0080 to U+009F, which includes CSI) and the
    /// Unicode line and paragraph separators become one space each.
    public static func safe(_ text: String, keep: Set<Unicode.Scalar> = ["\n"]) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if keep.contains(scalar) || !isUnsafe(scalar) { out.append(scalar) } else { out.append(" ") }
        }
        return String(out)
    }

    private static func isUnsafe(_ s: Unicode.Scalar) -> Bool {
        s.value < 0x20 || (0x7F...0x9F).contains(s.value) || s.value == 0x2028 || s.value == 0x2029
    }

    /// The name a file from the app may be saved under, or nil. Only the last path component counts, and it must be a
    /// plain name: not empty, `.` or `..`, not hidden, with no `:`, NUL or control character in it. (Done by hand: URL
    /// reads "" as the current folder and escapes NUL, which would hide the very things this refuses.)
    public static func safeFileName(_ name: String) -> String? {
        var parts = name.split(separator: "/", omittingEmptySubsequences: true)
        guard let last = parts.popLast().map(String.init) else { return nil }
        guard last != ".", last != "..", !last.hasPrefix(".") else { return nil }
        for scalar in last.unicodeScalars where scalar == ":" || scalar == "\0" || isUnsafe(scalar) { return nil }
        return last
    }
}
