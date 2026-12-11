import Foundation
@testable import MoneyCore

/// Seeded mutations of a valid encoding, for fuzzing the strict binary parsers: bit flips, truncations, extensions and
/// random bytes. The same seed gives the same mutations, so a failure replays exactly.
enum SyncFuzz {
    static func mutations(of valid: Data, seed: UInt64, count: Int) -> [Data] {
        var generator = SplitMix64(seed: seed)
        let original = [UInt8](valid)
        return (0..<count).map { _ in Data(mutate(original, &generator)) }
    }

    private static func mutate(_ original: [UInt8], _ g: inout SplitMix64) -> [UInt8] {
        var bytes = original
        switch Int.random(in: 0..<5, using: &g) {
        case 0:
            // Flips: one to three bits.
            guard !bytes.isEmpty else { return bytes }
            for _ in 0..<Int.random(in: 1...3, using: &g) {
                bytes[Int.random(in: 0..<bytes.count, using: &g)] ^= 1 << UInt8.random(in: 0...7, using: &g)
            }
        case 1:
            // A truncation: always shorter.
            guard !bytes.isEmpty else { return bytes }
            bytes = Array(bytes.prefix(Int.random(in: 0..<bytes.count, using: &g)))
        case 2:
            // An extension: one to sixteen random bytes on the end.
            bytes += random(Int.random(in: 1...16, using: &g), &g)
        case 3:
            // Random bytes in place: one to four of them.
            guard !bytes.isEmpty else { return bytes }
            for _ in 0..<Int.random(in: 1...4, using: &g) {
                bytes[Int.random(in: 0..<bytes.count, using: &g)] = UInt8.random(in: 0...255, using: &g)
            }
        default:
            // Random bytes throughout, up to twice the length.
            bytes = random(Int.random(in: 0...(2 * bytes.count), using: &g), &g)
        }
        return bytes
    }

    private static func random(_ count: Int, _ g: inout SplitMix64) -> [UInt8] {
        (0..<count).map { _ in UInt8.random(in: 0...255, using: &g) }
    }
}
