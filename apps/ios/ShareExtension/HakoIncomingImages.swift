import Foundation
import UniformTypeIdentifiers

enum HakoIncomingImages {
    static func read(_ providers: [NSItemProvider]) async throws -> [HakoSharedImage] {
        guard !providers.isEmpty, providers.count <= 3,
              providers.allSatisfy({ $0.hasItemConformingToTypeIdentifier(UTType.image.identifier) }) else {
            throw HakoShareError("请选择 1 至 3 张图片后分享到 Hako。")
        }
        var images: [HakoSharedImage] = []
        for provider in providers {
            try Task.checkCancellation()
            let file = try await copyFile(from: provider)
            defer { try? FileManager.default.removeItem(at: file) }
            let data = try await Task.detached(priority: .userInitiated) { try HakoShareImageEncoder.encode(file) }.value
            try Task.checkCancellation()
            images.append(HakoSharedImage(id: UUID(), data: data))
        }
        return images
    }

    private static func copyFile(from provider: NSItemProvider) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadFileRepresentation(forTypeIdentifier: UTType.image.identifier) { url, error in
                do {
                    if let error { throw error }
                    guard let url,
                          let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
                          size > 0, size <= 50_000_000 else { throw HakoShareError("无法读取图片，或原图超过 50 MB。") }
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("hako-share-" + UUID().uuidString)
                    // Provider URLs expire as soon as this completion returns.
                    try FileManager.default.copyItem(at: url, to: copy)
                    continuation.resume(returning: copy)
                } catch { continuation.resume(throwing: error) }
            }
        }
    }
}
