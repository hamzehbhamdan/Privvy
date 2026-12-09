import CoreImage
import Foundation
import Testing
@testable import MoneyCore

/// The QR code the Mac shows (Settings › Sync › Pair iPhone) and the code the iPhone reads back from it or from a paste.
@Suite struct DeviceSyncQRCodeTests {
    /// Reads the QR codes in an image, as a camera would.
    func read(_ image: CGImage) -> [String] {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: CIImage(cgImage: image)) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    @Test func qrCodeReadsBackAsTheSamePairing() throws {
        let pairing = NearbyPairing.generate(macDeviceID: UUID().uuidString)
        let image = try #require(DeviceSyncQRCode.image(for: pairing.qrString))
        // Crisp modules, big enough to scan from a screen: square, at least 200 pixels.
        #expect(image.width == image.height)
        #expect(image.width >= 200)

        let read = read(image)
        #expect(read == [pairing.qrString])
        #expect(try NearbyPairing(qrString: try #require(read.first)) == pairing)
    }

    @Test func pastedCodeWithSpacesStillPairs() throws {
        let pairing = NearbyPairing.generate(macDeviceID: "mac-test")
        for pasted in [" " + pairing.qrString, pairing.qrString + "\n", "\t" + pairing.qrString + " \n"] {
            #expect(try NearbyPairing(qrString: pasted) == pairing)
        }
        // Cut short in the middle: refused, never half a key.
        let cut = String(pairing.qrString.dropLast(5))
        #expect(throws: DeviceSyncError.malformed) { try NearbyPairing(qrString: cut) }
    }

    @Test func qrCodeOfNothingIsNil() {
        #expect(DeviceSyncQRCode.image(for: "") == nil)
    }
}
