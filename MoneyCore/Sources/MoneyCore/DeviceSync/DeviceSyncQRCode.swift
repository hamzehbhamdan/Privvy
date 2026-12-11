import CoreImage
import CoreImage.CIFilterBuiltins
import Foundation

/// The QR code a device shows to add another to its group (Settings › Sync): a join code's `JoinCode.text`, drawn crisp.
public enum DeviceSyncQRCode {
    /// Black modules on white, `scale` pixels each, with the standard margin. Nil for empty text, or if it couldn't be
    /// drawn.
    public static func image(for text: String, scale: Int = 10) -> CGImage? {
        guard !text.isEmpty, scale > 0 else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let code = filter.outputImage else { return nil }
        let scaled = code.transformed(by: CGAffineTransform(scaleX: CGFloat(scale), y: CGFloat(scale)))
        return CIContext().createCGImage(scaled, from: scaled.extent.integral)
    }
}
