// Text from bank data or the app is never trusted with the terminal: control characters are what drive it.
import Foundation

enum CLIText {
    /// Every C0 control (except those in `keep`), DEL, every C1 control (U+0080 to U+009F, which includes CSI) and the
    /// Unicode line and paragraph separators become one space each.
    static func safe(_ text: String, keep: Set<Unicode.Scalar> = ["\n"]) -> String {
        var out = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if keep.contains(scalar) || !isUnsafe(scalar) { out.append(scalar) } else { out.append(" ") }
        }
        return String(out)
    }

    private static func isUnsafe(_ s: Unicode.Scalar) -> Bool {
        s.value < 0x20 || (0x7F...0x9F).contains(s.value) || s.value == 0x2028 || s.value == 0x2029
    }
}
