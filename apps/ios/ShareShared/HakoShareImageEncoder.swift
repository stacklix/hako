import Foundation
import ImageIO
import UniformTypeIdentifiers

enum HakoShareImageEncoder {
    /// Downsample before decoding a full-sized screenshot to keep extension memory bounded.
    static func encode(_ url: URL) throws -> Data {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw HakoShareError("无法读取这张图片，请重新选择截图。")
        }
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                       kCGImageSourceCreateThumbnailWithTransform: true,
                       kCGImageSourceThumbnailMaxPixelSize: 2048] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else {
            throw HakoShareError("无法处理这张图片，请重新选择截图。")
        }
        for quality in [0.86, 0.68, 0.5] {
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { break }
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination), data.length <= HakoShareInbox.maximumImageBytes { return data as Data }
        }
        throw HakoShareError("图片压缩后仍超过 2 MB，请裁剪截图后重新分享。")
    }
}
