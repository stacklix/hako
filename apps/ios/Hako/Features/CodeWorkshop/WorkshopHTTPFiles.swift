import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class WorkshopHTTPUploadProgress: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let report: @MainActor @Sendable (Double) -> Void
    @MainActor private var active = true
    init(report: @escaping @MainActor @Sendable (Double) -> Void) { self.report = report }
    @MainActor func finish() { active = false }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        let value = min(0.95, Double(totalBytesSent) / Double(totalBytesExpectedToSend) * 0.95)
        Task { @MainActor in if active { report(value) } }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

@MainActor enum WorkshopHTTPFiles {
    private static let session = HTTPTransport.makeSession(requestTimeout: 60, resourceTimeout: 120)

    static func validate(_ response: URLResponse, data: Data, local: Bool) throws -> HTTPURLResponse {
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        guard http.statusCode == 200 || http.statusCode == 304 else {
            if let message = WorkshopNetworkConfiguration.handshakeFailureMessage(status: http.statusCode, local: local) {
                throw HakoError(message: message)
            }
            struct Failure: Decodable { struct Detail: Decodable { let code: String; let message: String }; let error: Detail }
            if data.count <= 8192, let failure = try? JSONDecoder().decode(Failure.self, from: data) {
                throw WorkshopFailure(code: failure.error.code, message: failure.error.message)
            }
            throw HakoError(message: "工坊文件传输失败（HTTP \(http.statusCode)）。")
        }
        return http
    }

    static func upload(request: URLRequest, file: URL, id: String, total: Int, digest: String, local: Bool,
                       progress: @escaping @MainActor @Sendable (Double) -> Void) async throws {
        var request = request
        request.httpMethod = "PUT"
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        request.setValue(String(total), forHTTPHeaderField: "Content-Length")
        request.setValue(digest, forHTTPHeaderField: "X-Content-SHA256")
        let prepared = request
        let delegate = WorkshopHTTPUploadProgress(report: progress)
        defer { delegate.finish() }
        let (data, response) = try await HTTPTransport.metadataOnly.withValue(true) {
            try await HTTPTransport.routedData(for: prepared, source: .codeWorkshop) { prepared in
                try await session.upload(for: prepared, fromFile: file, delegate: delegate)
            }
        }
        let http = try validate(response, data: data, local: local)
        struct Receipt: Decodable { let id: String; let total: Int; let sha256: String }
        guard http.statusCode == 200, data.count <= 8192 else { throw URLError(.badServerResponse) }
        let receipt = try JSONDecoder().decode(Receipt.self, from: data)
        guard receipt.id == id, receipt.total == total, receipt.sha256 == digest else { throw CocoaError(.coderReadCorrupt) }
    }

    static func artifact(request: URLRequest, cached: (Data, String)?, local: Bool, using suppliedSession: URLSession? = nil) async throws -> (Data, String) {
        let session = suppliedSession ?? Self.session
        var request = request
        if let cached { request.setValue("\"" + cached.1 + "\"", forHTTPHeaderField: "If-None-Match") }
        let (data, response) = try await HTTPTransport.data(for: request, using: session, source: .codeWorkshop, logBody: false, marketUsage: nil, marketGate: nil)
        let http = try validate(response, data: data, local: local)
        if http.statusCode == 304 {
            guard let cached, http.value(forHTTPHeaderField: "ETag") == "\"" + cached.1 + "\"" else { throw URLError(.badServerResponse) }
            return cached
        }
        guard data.count <= 2 * 1024 * 1024,
              http.mimeType == "text/html", let etag = http.value(forHTTPHeaderField: "ETag"),
              etag.count == 66, etag.first == "\"", etag.last == "\"" else { throw URLError(.badServerResponse) }
        let revision = String(etag.dropFirst().dropLast())
        guard revision.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw CocoaError(.coderReadCorrupt) }
        return (data, revision)
    }
}
