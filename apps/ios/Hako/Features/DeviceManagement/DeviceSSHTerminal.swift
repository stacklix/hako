import Foundation
import Combine

@MainActor final class DeviceSSHTerminal: HakoNativeTerminalData {
    @Published private(set) var connected = false
    @Published private(set) var connecting = false
    @Published private(set) var message: String?
    @Published private(set) var pendingHostKey: String?
    @Published private(set) var passwordPrompt: DeviceSSHPasswordPrompt?
    @Published private(set) var passwordTargetOverride: DeviceSSHPasswordTarget?
    @Published private(set) var testSucceeded = false
    @Published var control = false
    let display = HakoTerminalDisplay()
    private var socket: URLSessionWebSocketTask?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var messages: AsyncStream<URLSessionWebSocketTask.Message>.Continuation?
    private var generation = UUID()
    private var columns = 80
    private var rows = 24
    private var lastWindowSize: (columns: Int, rows: Int)?
    private var passwordDetector = DeviceSSHPasswordDetector()

    func connect(agentID: String, credentials: DeviceSSHCredentials, authentication: any AuthenticatedServerAccess, probe: Bool = false) {
        guard !connecting, !connected, credentials.isValid,
              agentID.range(of: #"\A[A-Za-z0-9_-]{1,80}\z"#, options: .regularExpression) != nil else { return }
        let ticket = UUID()
        generation = ticket
        let context = authentication.requestContext
        display.beginSession()
        message = nil
        pendingHostKey = nil
        passwordPrompt = nil
        passwordTargetOverride = nil
        passwordDetector.reset()
        testSucceeded = false
        connecting = true
        deadline = Task {
            do { try await Task.sleep(for: .seconds(25)) } catch { return }
            if generation == ticket { end("SSH 连接超时。") }
        }
        reader = Task {
            do {
                let (socket, hello) = try await authentication.openWebSocket("/ws/console/agents/terminal/" + agentID, logSource: .devices)
                defer { socket.cancel(with: .goingAway, reason: nil) }
                guard generation == ticket, authentication.requestContext == context else { return }
                self.socket = socket
                let greeting = String(decoding: hello, as: UTF8.self)
                guard greeting == "terminal_transport_ready" else { end(Self.status(greeting)); return }
                let login: [String: Any] = [
                    "username": credentials.username, "password": credentials.password,
                    "fingerprint": credentials.fingerprint, "columns": columns, "rows": rows,
                    "host": credentials.host, "port": credentials.port, "authentication": credentials.authentication.rawValue,
                    "privateKeyPath": credentials.privateKeyPath, "privateKeyPassphrase": credentials.privateKeyPassphrase,
                    "probe": probe,
                ]
                lastWindowSize = (columns, rows)
                try await socket.send(try Self.json(login))
                while !Task.isCancelled, generation == ticket {
                    let event = try await socket.receive()
                    guard !Task.isCancelled, generation == ticket, authentication.requestContext == context else { return }
                    switch event {
                    case .string("ssh_ready") where connecting && !credentials.fingerprint.isEmpty:
                        beginWriting(socket, ticket: ticket)
                        deadline?.cancel()
                        connecting = false
                        connected = true
                        resize(columns: columns, rows: rows)
                    case .data(let bytes) where connected && bytes.count <= 4096:
                        display.append(bytes)
                        updatePasswordPrompt(bytes)
                    case .string("ssh_tested") where probe && connecting && !credentials.fingerprint.isEmpty:
                        end(nil)
                        testSucceeded = true
                        return
                    case .string(let status):
                        if connecting, credentials.fingerprint.isEmpty,
                           let fingerprint = DeviceSSHCredentials.offeredFingerprint(status) {
                            end(nil)
                            pendingHostKey = fingerprint
                            return
                        }
                        end(Self.status(status)); return
                    default:
                        end("SSH 终端返回了无效消息。"); return
                    }
                }
            } catch {
                guard !Task.isCancelled, generation == ticket else { return }
                end((error as? ServerHTTPError)?.status == 404
                    ? "Hako 服务端暂不支持 SSH 终端，请先更新服务端。"
                    : "SSH 终端连接已断开。")
            }
        }
    }

    func send(_ bytes: Data) {
        guard connected else { return }
        passwordPrompt = nil
        passwordTargetOverride = nil
        passwordDetector.reset()
        var data = bytes
        if control, data.count == 1, let byte = data.first, (64...127).contains(byte) {
            data = Data([byte & 0x1f])
            control = false
        }
        guard data.count <= 131_072 else { message = "单次粘贴最多 128 KB。"; return }
        for offset in stride(from: 0, to: data.count, by: 4096) {
            enqueue(.data(data.subdata(in: offset..<min(offset + 4096, data.count))))
        }
    }

    func resize(columns: Int, rows: Int) {
        self.columns = max(2, min(1000, columns))
        self.rows = max(2, min(1000, rows))
        let size = (self.columns, self.rows)
        if let lastWindowSize, lastWindowSize == size { return }
        guard connected, let frame = try? Self.json(["columns": self.columns, "rows": self.rows]) else { return }
        lastWindowSize = size
        enqueue(frame)
    }

    func disconnect() { end(nil) }

    func selectPasswordTarget(_ target: DeviceSSHPasswordTarget, promptID: UUID) {
        guard connected, passwordPrompt?.id == promptID, target.isValid else { return }
        passwordTargetOverride = target
    }

    @discardableResult func submitPassword(_ password: String, promptID: UUID) -> Bool {
        guard connected, passwordPrompt?.id == promptID, DeviceSSHAccountPassword.validPassword(password) else { return false }
        control = false
        var bytes = Data(password.utf8)
        bytes.append(13)
        send(bytes)
        bytes.resetBytes(in: bytes.startIndex..<bytes.endIndex)
        return true
    }

    private func updatePasswordPrompt(_ bytes: Data) {
        let next = passwordDetector.append(bytes)
        if let next, let current = passwordPrompt, next.kind == current.kind,
           next.username == current.username, next.host == current.host, next.line == current.line { return }
        passwordPrompt = next
        passwordTargetOverride = nil
    }

    private func beginWriting(_ socket: URLSessionWebSocketTask, ticket: UUID) {
        let (stream, continuation) = AsyncStream<URLSessionWebSocketTask.Message>.makeStream(bufferingPolicy: .bufferingOldest(64))
        messages = continuation
        writer = Task {
            do {
                for await frame in stream { try await socket.send(frame) }
            } catch {
                if !Task.isCancelled, generation == ticket { end("SSH 输入发送失败，请重新连接。") }
            }
        }
    }

    private func enqueue(_ frame: URLSessionWebSocketTask.Message) {
        if case .dropped? = messages?.yield(frame) { end("SSH 输入过快，请重新连接。") }
    }

    private func end(_ message: String?) {
        generation = UUID()
        lastWindowSize = nil
        deadline?.cancel(); deadline = nil
        reader?.cancel(); reader = nil
        writer?.cancel(); writer = nil
        messages?.finish(); messages = nil
        socket?.cancel(with: .goingAway, reason: nil); socket = nil
        display.blur()
        control = false
        connecting = false
        connected = false
        self.message = message
        pendingHostKey = nil
        passwordPrompt = nil
        passwordTargetOverride = nil
        passwordDetector.reset()
    }

    private static func json(_ value: [String: Any]) throws -> URLSessionWebSocketTask.Message {
        .string(String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self))
    }

    private static func status(_ code: String) -> String {
        switch code {
        case "agent_offline": return "设备离线，请先连接 Windows Agent。"
        case "ssh_unsupported": return "设备尚未支持多会话终端，请更新 Kage 和 Hako 服务端。"
        case "ssh_busy": return "当前设备的在线终端已达到上限，请先断开一个会话。"
        case "ssh_unavailable": return "无法建立设备终端通道，请检查 Kage 连接。"
        case "ssh_host_key_mismatch": return "SSH 主机指纹不匹配，连接已中止。"
        case "ssh_invalid_login": return "SSH 登录信息无效，请检查设置。"
        case "ssh_authentication_failed": return "SSH 身份验证失败，请检查账号、密码或设备上的私钥。"
        case "ssh_failed": return "无法建立 SSH 连接，请检查主机、端口、登录信息及私钥路径。"
        case "ssh_ended": return "SSH 会话已结束。"
        default: return "SSH 终端返回了无效消息。"
        }
    }
}
