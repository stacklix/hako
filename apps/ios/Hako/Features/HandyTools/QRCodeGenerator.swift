import CoreImage.CIFilterBuiltins
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct QRCodeImage: @unchecked Sendable {
    // CGImage and Data are immutable snapshots shared with the main actor for preview/saving.
    let image: CGImage
    let png: Data
    var pixelSize: Int { image.width }
}

enum QRCodeGenerator {
    static func generate(_ payload: QRCodePayload) throws -> QRCodeImage {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = payload.data
        filter.correctionLevel = "M"
        guard let output = filter.outputImage,
              let original = CIContext().createCGImage(output, from: output.extent),
              original.width == original.height, original.width > 0 else {
            throw QRCodeGenerationError.renderingFailed
        }
        // Preserve whole QR modules and at least four blank modules on every side.
        let border = 4
        let modules = original.width + border * 2
        let scale = max(1, 1_024 / modules)
        let pixels = modules * scale
        guard let context = CGContext(data: nil, width: pixels, height: pixels,
            bitsPerComponent: 8, bytesPerRow: pixels * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw QRCodeGenerationError.renderingFailed
        }
        context.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: pixels, height: pixels))
        context.interpolationQuality = .none
        context.setShouldAntialias(false)
        context.draw(original, in: CGRect(x: border * scale, y: border * scale,
            width: original.width * scale, height: original.height * scale))
        guard let image = context.makeImage() else { throw QRCodeGenerationError.renderingFailed }
        let bytes = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, 1, nil) else {
            throw QRCodeGenerationError.renderingFailed
        }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw QRCodeGenerationError.renderingFailed }
        return QRCodeImage(image: image, png: bytes as Data)
    }
}
