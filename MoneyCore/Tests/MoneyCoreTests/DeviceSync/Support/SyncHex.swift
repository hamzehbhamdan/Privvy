import CryptoKit
import Foundation

/// Lowercase hex, for known-answer tests. Test-only: the app never turns a key into text.
extension Data {
    var hex: String { map { String(format: "%02x", $0) }.joined() }
}

extension SymmetricKey {
    var hex: String { withUnsafeBytes { Data($0) }.hex }
}
