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
    private var socket: DeviceTerminalChannel?
    private var reader: Task<Void, Never>?
    private var writer: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var input = DeviceSSHInputBuffer()
    private var windowFrame: URLSessionWebSocketTask.Message?
    private var generation = UUID()
    private var columns = 80
    private var rows = 24
    private var lastWindowSize: (columns: Int, rows: Int)?
    private var passwordDetector = DeviceSSHPasswordDetector()

    func connect(agentID: String, credentials: DeviceSSHCredentials, probe: Bool = false, powerShell: Bool = false) {
        guard !connecting, !connected, (powerShell ? !probe : credentials.isValid),
              agentID.range(of: #"\A[A-Za-z0-9_-]{1,80}\z"#, options: .regularExpression) != nil else { return }
        let ticket = UUID()
        generation = ticket
        let client = DeviceManagementClient.shared
        let context = client.requestContext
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
            if generation == ticket { end("终端连接超时。") }
        }
        reader = Task {
            do {
                guard client.requestContext == context else { throw CancellationError() }
                let (socket, hello) = try await client.openTerminal(agentID: agentID)
                defer { socket.socket.cancel(with: .goingAway, reason: nil) }
                guard generation == ticket, client.requestContext == context else { throw CancellationError() }
                self.socket = socket
                let greeting = String(decoding: hello, as: UTF8.self)
                guard greeting == "terminal_transport_ready" else { end(Self.status(greeting)); return }
                let login: [String: Any] = powerShell ? ["shell": "powershell", "columns": columns, "rows": rows] : [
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
                    guard !Task.isCancelled, generation == ticket, client.requestContext == context else { throw CancellationError() }
                    switch event {
                    case .string("powershell_ready") where powerShell && connecting:
                        deadline?.cancel()
                        connecting = false
                        connected = true
                        resize(columns: columns, rows: rows)
                    case .string("ssh_ready") where connecting && !credentials.fingerprint.isEmpty:
                        deadline?.cancel()
                        connecting = false
                        connected = true
                        resize(columns: columns, rows: rows)
                    case .data(let bytes) where connected && bytes.count <= 4096:
                        display.append(bytes)
                        if !powerShell { updatePasswordPrompt(bytes) }
                    case .string("ssh_tested") where probe && connecting && !credentials.fingerprint.isEmpty:
                        end(nil)
                        testSucceeded = true
                        return
                    case .string(let status):
                        if !powerShell, connecting, credentials.fingerprint.isEmpty,
                           let fingerprint = DeviceSSHCredentials.offeredFingerprint(status) {
                            end(nil)
                            pendingHostKey = fingerprint
                            return
                        }
                        end(Self.status(status)); return
                    default:
                        end("终端返回了无效消息。"); return
                    }
                }
            } catch {
                guard !Task.isCancelled, generation == ticket else { return }
                if client.isPairedMode {
                    end((error as? HakoError)?.localizedDescription ?? "SSH 直连已断开，请检查网络和直连配对状态。")
                    return
                }
                end((error as? ServerHTTPError)?.status == 404
                    ? "Hako 服务端暂不支持 SSH 终端，请先更新服务端。"
                    : "终端连接已断开。")
            }
        }
    }

    func send(_ bytes: Data) {
        guard connected else { return }
        var data = bytes
        if control, data.count == 1, let byte = data.first, (64...127).contains(byte) {
            data = Data([byte & 0x1f])
            control = false
        }
        guard data.count <= 131_072 else { message = "单次粘贴最多 128 KB。"; return }
        guard input.append(data) else { message = "待发送的终端输入过多，请稍后再粘贴。"; return }
        passwordPrompt = nil
        passwordTargetOverride = nil
        passwordDetector.reset()
        beginWriting()
    }

    func resize(columns: Int, rows: Int) {
        self.columns = max(2, min(1000, columns))
        self.rows = max(2, min(1000, rows))
        let size = (self.columns, self.rows)
        if let lastWindowSize, lastWindowSize == size { return }
        guard connected, let frame = try? Self.json(["columns": self.columns, "rows": self.rows]) else { return }
        lastWindowSize = size
        windowFrame = frame
        beginWriting()
    }

    func disconnect() { end(nil) }

    func checkConnection() {
        guard connected, let socket else { return }
        let ticket = generation
        socket.socket.sendPing { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                if let self, self.generation == ticket { self.end("终端连接已断开，请重新连接。") }
            }
        }
    }

    func selectPasswordTarget(_ target: DeviceSSHPasswordTarget, promptID: UUID) {
        guard connected, passwordPrompt?.id == promptID, target.isValid else { return }
        passwordTargetOverride = target
    }

    @discardableResult func submitPassword(_ password: String, promptID: UUID) -> Bool {
        guard connected, passwordPrompt?.id == promptID, DeviceSSHAccountPassword.validPassword(password) else { return false }
        guard password.utf8.count + 1 <= DeviceSSHInputBuffer.capacity - input.count else {
            message = "待发送的 SSH 输入过多，请稍后再输入密码。"; return false
        }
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

    private func beginWriting() {
        guard writer == nil, connected, let socket else { return }
        let ticket = generation
        writer = Task {
            do {
                while !Task.isCancelled, generation == ticket {
                    if let frame = windowFrame {
                        windowFrame = nil
                        try await socket.send(frame)
                    } else if let bytes = input.next() {
                        try await socket.send(.data(bytes))
                    } else { break }
                }
                if generation == ticket { writer = nil }
            } catch {
                if !Task.isCancelled, generation == ticket { end("终端输入发送失败，请重新连接。") }
            }
        }
    }

    private func end(_ message: String?) {
        generation = UUID()
        lastWindowSize = nil
        deadline?.cancel(); deadline = nil
        reader?.cancel(); reader = nil
        writer?.cancel(); writer = nil
        input.reset(); windowFrame = nil
        socket?.socket.cancel(with: .goingAway, reason: nil); socket = nil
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
        case "powershell_denied": return "设备未授权本机 PowerShell，请更新 Kage 和 Hako 服务端，并检查设备配对或 Hako 登录。"
        case "powershell_failed": return "本机 PowerShell 启动或运行失败，请检查设备上的 PowerShell 和伪控制台。"
        case "powershell_ended": return "PowerShell 会话已结束。"
        case "ssh_login": return "Hako 服务端仍在使用旧版终端协议，请先部署新版服务端，再更新 Kage。当前尚未进行 SSH 账号密码验证。"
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
