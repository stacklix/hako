import Foundation

struct QRCodePayload: Sendable {
    static let maximumByteCount = 2_000
    let data: Data

    init(_ text: String) throws {
        guard !text.isEmpty else { throw QRCodeGenerationError.empty }
        guard text.utf8.count <= Self.maximumByteCount else { throw QRCodeGenerationError.tooLong }
        data = Data(text.utf8)
    }
}

enum QRCodeGenerationError: LocalizedError {
    case empty, tooLong, renderingFailed

    var errorDescription: String? {
        switch self {
        case .empty: "请输入要生成二维码的内容。"
        case .tooLong: "内容超过 2000 个 UTF-8 字节，请缩短后重试。"
        case .renderingFailed: "无法生成二维码，请检查内容后重试。"
        }
    }
}
