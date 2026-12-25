import CoreGraphics
import Foundation
import ImageIO
import Vision

@main struct QRCodeImageTests {
    static func main() throws {
        for text in ["Hako QR 123", "中文二维码\n第二行 🧭", "  前后空格\n", String(repeating: "a", count: 2_000)] {
            let generated = try QRCodeGenerator.generate(QRCodePayload(text))
            precondition(generated.pixelSize <= 1_024 && generated.pixelSize >= 800)
            precondition(generated.png.starts(with: [137, 80, 78, 71, 13, 10, 26, 10]))
            let source = CGImageSourceCreateWithData(generated.png as CFData, nil)!
            let image = CGImageSourceCreateImageAtIndex(source, 0, nil)!
            precondition(image.width == generated.pixelSize && image.height == generated.pixelSize)
            let request = VNDetectBarcodesRequest()
            request.symbologies = [.qr]
            try VNImageRequestHandler(cgImage: image).perform([request])
            precondition(request.results?.contains { $0.payloadStringValue == text } == true,
                         "The exported PNG must decode to the complete original text")
            // Decode the PNG's actual pixels to inspect opaque, binary modules and its quiet zone.
            let count = image.width * image.height * 4
            var rgba = [UInt8](repeating: 0, count: count)
            rgba.withUnsafeMutableBytes { bytes in
                let context = CGContext(data: bytes.baseAddress, width: image.width, height: image.height,
                    bitsPerComponent: 8, bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            }
            for offset in stride(from: 0, to: count, by: 4) {
                precondition(rgba[offset] == 0 || rgba[offset] == 255)
                precondition(rgba[offset] == rgba[offset + 1] && rgba[offset] == rgba[offset + 2])
                precondition(rgba[offset + 3] == 255)
            }
            for x in 0..<image.width { precondition(rgba[x * 4] == 255) }
        }
        print("QRCode PNG: round-trip decoding, exact content, opaque pixels and white border passed")
    }
}
