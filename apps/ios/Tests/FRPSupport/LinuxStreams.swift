#if os(Linux)
import Foundation
import Glibc

// Test-only TLS I/O adapter. Protocol, cipher, mux and visitor are the production Swift files.
// iOS uses FRPNetworkStream with Network.framework and Security trust evaluation instead.
final class FRPOpenSSLStream: FRPStream, @unchecked Sendable {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    private let readQueue = DispatchQueue(label: "frp.lab.tls.read")
    private let writeQueue = DispatchQueue(label: "frp.lab.tls.write")
    private let lock = NSLock()
    private var stopped = false
    private let configuration: FRPConfiguration
    private let caFile: String
    init(configuration: FRPConfiguration, caFile: String) { self.configuration = configuration; self.caFile = caFile }
    func start() async throws {
        try Task.checkCancellation()
        try lock.withLock {
            guard !stopped else { throw CancellationError() }
            process.executableURL = URL(fileURLWithPath: "/usr/bin/openssl")
            let name = configuration.tlsServerName.isEmpty ? configuration.serverHost : configuration.tlsServerName
            var arguments = ["s_client", "-quiet", "-servername", name,
                "-connect", "\(configuration.serverHost):\(configuration.serverPort)"]
            if configuration.verifyTLSCertificate {
                arguments += ["-verify_return_error", "-verify_hostname", name, "-CAfile", caFile]
            }
            process.arguments = arguments
            process.standardInput = input; process.standardOutput = output
            process.standardError = FileHandle.nullDevice // Don't leak fixture details into a shared log.
            try process.run()
        }
    }
    func read(maximum: Int) async throws -> Data {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                readQueue.async { [self] in
                    var bytes = [UInt8](repeating: 0, count: maximum)
                    var count: Int
                    repeat { count = Glibc.read(output.fileHandleForReading.fileDescriptor, &bytes, maximum) } while count < 0 && errno == EINTR
                    if count < 0 { continuation.resume(throwing: FRPFailure("lab TLS pipe read failed")) }
                    else { continuation.resume(returning: Data(bytes.prefix(count))) }
                }
            }
        } onCancel: { self.cancel() }
    }
    func write(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                writeQueue.async { [self] in
                    do { try input.fileHandleForWriting.write(contentsOf: data); continuation.resume() }
                    catch { continuation.resume(throwing: error) }
                }
            }
        } onCancel: { self.cancel() }
    }
    func finishWriting() async throws { try input.fileHandleForWriting.close() }
    func cancel() {
        lock.withLock {
            guard !stopped else { return }; stopped = true
            if process.isRunning { process.terminate() }
            // Close the parent's copies of pipe ends that otherwise keep a blocked read alive.
            try? output.fileHandleForWriting.close()
            try? input.fileHandleForReading.close()
        }
    }
    deinit { if process.isRunning { process.terminate() } }
}

final class FRPPOSIXStream: FRPStream, @unchecked Sendable {
    private let fd: Int32
    private let endpoint: sockaddr_in?
    private let readQueue = DispatchQueue(label: "frp.lab.socket.read")
    private let writeQueue = DispatchQueue(label: "frp.lab.socket.write")
    init(_ fd: Int32) { self.fd = fd; endpoint = nil }
    // The interoperability lab connects only to its isolated IPv4 loopback services.
    init(host: String, port: Int) throws {
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET); address.sin_port = UInt16(port).bigEndian
        guard inet_pton(AF_INET, host, &address.sin_addr) == 1 else { throw FRPFailure("lab IPv4 host required") }
        fd = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { throw FRPFailure("lab socket failed") }
        endpoint = address
    }
    func start() async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            guard let endpoint else { return }
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                writeQueue.async { [self] in
                    var address = endpoint
                    let result = withUnsafePointer(to: &address) {
                        $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glibc.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
                    }
                    if result == 0 { continuation.resume() }
                    else { continuation.resume(throwing: FRPFailure("lab TCP connect failed")) }
                }
            }
            try Task.checkCancellation()
        } onCancel: { self.cancel() }
    }
    func read(maximum: Int) async throws -> Data {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                readQueue.async { [self] in
                    var bytes = [UInt8](repeating: 0, count: maximum)
                    let count = Glibc.recv(fd, &bytes, maximum, 0)
                    if count < 0 { continuation.resume(throwing: FRPFailure("lab socket read failed")) }
                    else { continuation.resume(returning: Data(bytes.prefix(count))) }
                }
            }
        } onCancel: { self.cancel() }
    }
    func write(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                writeQueue.async { [self] in
                    var offset = 0
                    while offset < data.count {
                        let count = data.withUnsafeBytes { Glibc.send(fd, $0.baseAddress!.advanced(by: offset), data.count - offset, Int32(MSG_NOSIGNAL)) }
                        if count <= 0 { continuation.resume(throwing: FRPFailure("lab socket write failed")); return }
                        offset += count
                    }
                    continuation.resume()
                }
            }
        } onCancel: { self.cancel() }
    }
    func finishWriting() async throws { _ = Glibc.shutdown(fd, Int32(SHUT_WR)) }
    func cancel() { _ = Glibc.shutdown(fd, Int32(SHUT_RDWR)) }
    deinit { _ = Glibc.close(fd) }
}

final class FRPLabListener: @unchecked Sendable {
    private let fd: Int32
    init(port: UInt16, engine: FRPVisitor) throws {
        fd = Glibc.socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
        guard fd >= 0 else { throw FRPFailure("lab socket failed") }
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET); address.sin_port = port.bigEndian; address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Glibc.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
        guard result == 0, Glibc.listen(fd, 32) == 0 else { _ = Glibc.close(fd); throw FRPFailure("lab bind failed") }
        DispatchQueue(label: "frp.lab.accept").async { [self] in
            while true {
                let socket = Glibc.accept(fd, nil, nil)
                if socket < 0 { return }
                let stream = FRPPOSIXStream(socket)
                Task { await engine.forward(stream) }
            }
        }
    }
    func cancel() { _ = Glibc.shutdown(fd, Int32(SHUT_RDWR)) }
    deinit { _ = Glibc.close(fd) }
}
#endif
