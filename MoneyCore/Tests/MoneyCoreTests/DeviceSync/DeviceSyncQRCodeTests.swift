import CoreImage
import Foundation
import Testing
@testable import MoneyCore

/// The QR code a device shows to add another (a join code), and the code read back from it or from a paste.
@Suite struct DeviceSyncQRCodeTests {
    /// Reads the QR codes in an image, as a camera would.
    func read(_ image: CGImage) -> [String] {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil, options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        return (detector?.features(in: CIImage(cgImage: image)) ?? []).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    }

    static func offer() throws -> JoinOffer {
        JoinOffer(deviceID: try DeviceIdentity.make().deviceID, now: Date(), uptime: .seconds(100))
    }

    @Test func qrCodeReadsBackAsTheSameJoinCode() throws {
        let code = try #require(try Self.offer().code)
        let image = try #require(DeviceSyncQRCode.image(for: code.text))
        // Crisp modules, big enough to scan from a screen: square, at least 200 pixels.
        #expect(image.width == image.height)
        #expect(image.width >= 200)

        let read = read(image)
        #expect(read == [code.text])
        #expect(try JoinCode.parse(try #require(read.first)) == code)
    }

    /// The scan and paste paths trim whitespace and newlines before parsing (`JoinCode.parse` itself doesn't): a pasted
    /// code with spaces around it joins.
    @Test func pastedCodeWithSpacesStillJoinsOnceTrimmed() throws {
        let code = try #require(try Self.offer().code)
        for pasted in [" " + code.text, code.text + "\n", "\t" + code.text + " \n"] {
            #expect(throws: DeviceSyncError.malformed) { try JoinCode.parse(pasted) }
            #expect(try JoinCode.parse(pasted.trimmingCharacters(in: .whitespacesAndNewlines)) == code)
        }
        // Cut short in the middle: refused, never half a secret.
        let cut = String(code.text.dropLast(5))
        #expect(throws: DeviceSyncError.malformed) { try JoinCode.parse(cut) }
    }

    @Test func qrCodeOfNothingIsNil() {
        #expect(DeviceSyncQRCode.image(for: "") == nil)
    }
}
