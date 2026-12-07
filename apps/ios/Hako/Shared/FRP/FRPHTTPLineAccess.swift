import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Line streams use the same pinned SOCKS5 session as finite HTTP operations.
protocol FRPHTTPLineAccess: FRPHTTPAccess {
    func lines(for request: URLRequest, connectionID: UUID,
               receive: @escaping @Sendable (String) async throws -> Void) async throws
}

enum HakoHTTPLineStream {
    static func read(_ request: URLRequest, session: URLSession,
                     receive: @escaping @Sendable (String) async throws -> Void) async throws {
        #if !os(Linux) && !os(Windows)
        let (bytes, response) = try await session.bytes(for: HakoHTTPUserAgent.applying(to: request))
        defer { bytes.task.cancel() }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            throw FRPHTTPUnavailable(message: "流式接口拒绝连接（HTTP \(code)），请检查对应凭据与地址。")
        }
        try await withTaskCancellationHandler {
            var line = Data()
            for try await byte in bytes {
                try Task.checkCancellation()
                if byte == 10 {
                    if !line.isEmpty {
                        guard let text = String(data: line, encoding: .utf8) else { throw FRPHTTPUnavailable(message: "流式响应编码无效。") }
                        try await receive(text.trimmingCharacters(in: .newlines))
                    }
                    line.removeAll(keepingCapacity: true)
                } else {
                    guard line.count < 256 * 1024 else { throw FRPHTTPUnavailable(message: "单条流式响应过大，已停止读取。") }
                    line.append(byte)
                }
            }
        } onCancel: { bytes.task.cancel() }
        throw FRPHTTPUnavailable(message: "实时连接已关闭，请重新连接。")
        #else
        throw FRPHTTPUnavailable(message: "此平台未提供 URLSession 流式传输。")
        #endif
    }
}
