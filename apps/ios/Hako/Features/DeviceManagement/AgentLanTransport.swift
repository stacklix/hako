import Foundation
import CryptoKit

enum DeviceSecretCommand {
    static let connection = "query.secrets.connection"
    static let list = "query.secrets.list"
    static let get = "query.secrets.get"
    static let add = "action.secrets.add"
    static let update = "action.secrets.update"
    static let delete = "action.secrets.delete"

    static func isSecret(_ method: String) -> Bool {
        method != connection && (method.hasPrefix("query.secrets.") || method.hasPrefix("action.secrets."))
    }
}

enum AgentLanDescriptor {
    static let command = "query.network.lan"
}

struct KageGreeting: Decodable {
    let deviceId: String
    let grant: Data?
    let name: String
    let session: UUID
    let capabilities: [ConsoleAgentCapability]
}

struct PairedTerminalTicket: Decodable {
    static let command = "terminal.open"
    let id: UUID
    let key: Data
}

// Both transports deliver the same text status/control and binary terminal messages.
@MainActor final class DeviceTerminalChannel {
    let socket: URLSessionWebSocketTask
    private let ticket: PairedTerminalTicket?
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    init(_ socket: URLSessionWebSocketTask, ticket: PairedTerminalTicket? = nil) {
        self.socket = socket
        self.ticket = ticket
    }

    private func aad(_ ticket: PairedTerminalTicket, direction: String, sequence: UInt64) -> Data {
        Data("hako-agent-lan-v1:terminal:\(ticket.id.uuidString.lowercased()):\(direction):\(sequence)".utf8)
    }

    func send(_ message: URLSessionWebSocketTask.Message) async throws {
        guard let ticket else { try await socket.send(message); return }
        var plain = Data()
        switch message {
        case .string(let text): plain.append(1); plain.append(contentsOf: text.utf8)
        case .data(let bytes): plain.append(2); plain.append(bytes)
        @unknown default: throw URLError(.badServerResponse)
        }
        guard plain.count <= 65536 else { throw URLError(.dataLengthExceedsMaximum) }
        let box = try AES.GCM.seal(plain, using: SymmetricKey(data: ticket.key),
                                   authenticating: aad(ticket, direction: "client", sequence: sent))
        guard let combined = box.combined else { throw CocoaError(.coderInvalidValue) }
        sent += 1
        try await socket.send(.data(combined))
    }

    func receive() async throws -> URLSessionWebSocketTask.Message {
        let message = try await socket.receive()
        guard let ticket else { return message }
        guard case .data(let encrypted) = message, (29...65564).contains(encrypted.count) else {
            throw URLError(.badServerResponse)
        }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: SymmetricKey(data: ticket.key),
                                     authenticating: aad(ticket, direction: "server", sequence: received))
        received += 1
        switch plain.first {
        case 1: return .string(String(decoding: plain.dropFirst(), as: UTF8.self))
        case 2: return .data(Data(plain.dropFirst()))
        default: throw URLError(.badServerResponse)
        }
    }
}

@MainActor final class AgentLanTransport {
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 12
        return URLSession(configuration: configuration, delegate: NoRedirectDelegate(), delegateQueue: nil)
    }()

    func terminal(profile: KageProfile, endpoint: DeviceEndpoint, ticket: PairedTerminalTicket) async throws -> (DeviceTerminalChannel, Data) {
        let path = "/agent/v1/terminal/" + ticket.id.uuidString.lowercased()
        guard ticket.key.count == 32 else { throw URLError(.badServerResponse) }
        var request = try endpoint.request(path, socket: true)
        let proof = HMAC<SHA256>.authenticationCode(for: Data(("GET " + path).utf8),
                                                    using: SymmetricKey(data: profile.grant.suffix(32)))
        request.setValue("Bearer " + Data(proof).base64EncodedString(), forHTTPHeaderField: "Authorization")
        let socket = session.webSocketTask(with: HakoHTTPUserAgent.applying(to: request))
        socket.maximumMessageSize = 65564
        let channel = DeviceTerminalChannel(socket, ticket: ticket)
        socket.resume()
        do {
            return try await withTaskCancellationHandler {
                guard case .string(let greeting) = try await channel.receive() else { throw URLError(.badServerResponse) }
                try Task.checkCancellation()
                return (channel, Data(greeting.utf8))
            } onCancel: { socket.cancel(with: .goingAway, reason: nil) }
        } catch {
            socket.cancel(with: .goingAway, reason: nil)
            throw error
        }
    }

    func greet(endpoint: DeviceEndpoint, deviceID: String, grant: Data, pair: Bool) async throws -> KageGreeting {
        let data = try await pairedRequest(endpoint: endpoint, grant: grant, sessionID: nil,
            method: pair ? "pair" : "hello", version: 1, params: deviceID.isEmpty ? [:] : ["deviceId": deviceID])
        switch try JSONDecoder().decode(ConsoleAgentReply<KageGreeting>.self, from: data) {
        case .failure(let error): throw error
        case .result(let greeting):
            guard !greeting.deviceId.isEmpty, deviceID.isEmpty || deviceID == greeting.deviceId else {
                throw HakoError(message: "设备 ID 与所选电脑不一致，请检查直连地址。")
            }
            return greeting
        }
    }

    func pairedRequest(endpoint: DeviceEndpoint, grant: Data, sessionID: UUID?, method: String,
                       version: Int, params: [String: Any]) async throws -> Data {
        guard grant.count == 64 else { throw HakoError(message: "请先完成直连配对。") }
        do {
            return try await request(endpoint: endpoint, key: SymmetricKey(data: grant.prefix(32)),
                                     method: method, version: version, params: params,
                                     token: SymmetricKey(data: grant.suffix(32)), sessionID: sessionID)
        } catch {
            try Task.checkCancellation()
            throw HakoError(message: method == "pair" ? "配对未确认，请核对设备 ID、地址、配对码和两端时间。"
                : "直连未确认，请检查地址、网络和配对。已发出的操作请先核实结果。")
        }
    }

    private func request(endpoint: DeviceEndpoint, key: SymmetricKey, method: String, version: Int,
                         params: [String: Any], token: SymmetricKey, sessionID: UUID?) async throws -> Data {
        let pairing = method == "pair"
        let aadPrefix = "hako-agent-lan-v1:" + (pairing ? "pair:" : "paired:")
        var request = try endpoint.request("/agent/v1/paired")
        let id = UUID().uuidString
        var message: [String: Any] = ["id": id, "timestamp": Int64(Date().timeIntervalSince1970 * 1000),
                                      "method": method, "version": version, "params": params]
        if let sessionID { message["session"] = sessionID.uuidString }
        let plain = try JSONSerialization.data(withJSONObject: message)
        guard plain.count <= 65536 else { throw URLError(.dataLengthExceedsMaximum) }
        let sealed = try AES.GCM.seal(plain, using: key, authenticating: Data((aadPrefix + "request").utf8))
        guard let combined = sealed.combined else { throw CocoaError(.coderInvalidValue) }
        request.timeoutInterval = 12
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let envelope: [String: Any] = ["version": 1, "payload": combined.base64EncodedString(), "pair": pairing]
        let encoded = try JSONSerialization.data(withJSONObject: envelope)
        request.httpBody = encoded
        let proof = HMAC<SHA256>.authenticationCode(for: encoded, using: token)
        request.setValue("Bearer " + Data(proof).base64EncodedString(), forHTTPHeaderField: "Authorization")
        let (bytes, response) = try await session.bytes(for: HakoHTTPUserAgent.applying(to: request))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { throw URLError(.badServerResponse) }
        var body = Data()
        for try await byte in bytes {
            guard body.count < 96 * 1024 else { throw URLError(.dataLengthExceedsMaximum) }
            body.append(byte)
        }
        struct Wire: Decodable { let version: Int; let payload: String }
        let wire = try JSONDecoder().decode(Wire.self, from: body)
        guard wire.version == 1, let encrypted = Data(base64Encoded: wire.payload), (28...65564).contains(encrypted.count) else {
            throw URLError(.badServerResponse)
        }
        let result = try AES.GCM.open(AES.GCM.SealedBox(combined: encrypted), using: key,
                                      authenticating: Data((aadPrefix + "response").utf8))
        struct Correlation: Decodable { let id: String }
        guard try JSONDecoder().decode(Correlation.self, from: result).id == id else { throw URLError(.badServerResponse) }
        return result
    }
}
