import Foundation
import Combine
import UIKit

@MainActor final class DeviceSSHSession: Identifiable {
    let id = UUID()
    let connection: DeviceSSHConnection
    let ordinal: Int
    private(set) var fingerprint: String
    let terminal = DeviceSSHTerminal()
    init(connection: DeviceSSHConnection, ordinal: Int) {
        self.connection = connection; self.ordinal = ordinal; self.fingerprint = connection.credentials.fingerprint
    }
    func setFingerprint(_ value: String) { fingerprint = value }
    var title: String { connection.name + (ordinal > 1 ? " · \(ordinal)" : "") }
    var isLive: Bool { terminal.connected || terminal.connecting || terminal.pendingHostKey != nil }
    var stateTitle: String {
        if terminal.connected { return "已连接" }
        if terminal.connecting { return "连接中" }
        if terminal.pendingHostKey != nil { return "待确认主机" }
        return "已断开"
    }
}

@MainActor final class DeviceSSHTerminalStore: ObservableObject {
    let agentID: String
    private let account: String
    private let storage: any SecretStorage
    private let authentication: any AuthenticatedServerAccess
    private let syncOrigin: String
    private let syncOwner: String
    @Published private(set) var synchronizing = false
    @Published private(set) var syncStatus = "与 Sora Web 共用密码加密的连接备份"
    @Published private(set) var configuration = DeviceSSHConfiguration()
    @Published private(set) var sessions: [DeviceSSHSession] = []
    @Published var selectedID: UUID?
    @Published private(set) var revision = 0
    @Published private(set) var error: String?
    private var loaded = false
    private var observers: [UUID: AnyCancellable] = [:]
    private var nextOrdinals: [UUID: Int] = [:]
    var selected: DeviceSSHSession? { sessions.first { $0.id == selectedID } }
    var liveSessions: [DeviceSSHSession] { sessions.filter(\.isLive) }
    var onlineCount: Int { sessions.filter { $0.terminal.connected }.count }

    init(agentID: String, account: String, storage: (any SecretStorage)? = nil,
         authentication: (any AuthenticatedServerAccess)? = nil) {
        self.agentID = agentID; self.account = account
        self.storage = storage ?? SecureStorage.namespace("me.stackli.hako.devices.ssh.connections")
        let access = authentication ?? AuthenticatedServerService.shared
        self.authentication = access
        self.syncOrigin = access.serverURL; self.syncOwner = access.username
    }

    func load() {
        guard !loaded else { return }
        do {
            if let data = try storage.read(account: account) {
                let value = try JSONDecoder().decode(DeviceSSHConfiguration.self, from: data)
                guard value.isValid else { throw CocoaError(.coderReadCorrupt) }
                configuration = value
            }
            loaded = true; error = nil
        } catch { self.error = "无法读取终端连接，请解锁设备后重试。" }
    }

    private func save(_ next: DeviceSSHConfiguration) throws {
        guard loaded, next.isValid else { throw CocoaError(.coderInvalidValue) }
        try storage.save(JSONEncoder().encode(next), account: account, accessibility: .whenUnlocked)
        configuration = next; error = nil
    }

    enum BackupOperation: String, Identifiable {
        case save, pull
        var id: String { rawValue }
        var title: String { self == .save ? "保存配置到后台" : "从后台拉取" }
    }
    func synchronize(_ operation: BackupOperation, password: String) async throws {
        load()
        guard loaded, !synchronizing else { throw HakoError(message: "请先读取连接，或等待当前备份操作完成。") }
        guard authentication.serverURL == syncOrigin, authentication.username == syncOwner,
              authentication.authenticated, !authentication.logoutPending else {
            throw HakoError(message: "请先登录主应用的 Hako 服务，再访问连接备份。")
        }
        guard !password.isEmpty, password.utf16.count <= 1024 else { throw HakoError(message: "请输入备份密码（最多 1024 个字符）。") }
        let context = authentication.requestContext
        func check() throws {
            try Task.checkCancellation()
            guard authentication.requestContext == context, authentication.serverURL == syncOrigin,
                  authentication.username == syncOwner, authentication.authenticated, !authentication.logoutPending else { throw CancellationError() }
        }
        synchronizing = true
        defer { synchronizing = false }
        do {
            try check()
            let path = "/api/v1/connection-backups/terminal/" + agentID
            var input: [String: Any] = ["operation": operation == .save ? "encrypt" : "decrypt",
                "owner": syncOwner, "kind": "terminal", "scope": agentID, "password": password]
            let local = configuration
            if operation == .save {
                input["payload"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(DeviceTerminalBackupPayload(local)))
                syncStatus = "正在加密连接配置…"
                let envelope = try await DeviceTerminalBackupCrypto.run(input)
                try check()
                syncStatus = "正在保存加密备份…"
                _ = try await authentication.send(path, method: "PUT", body: envelope, logSource: .devices)
                try check()
                syncStatus = "已保存到后台，可在 Sora Web 使用同一密码拉取"
            } else {
                syncStatus = "正在读取后台备份…"
                let data = try await authentication.send(path, method: "GET", body: nil, logSource: .devices)
                try check()
                guard data.count <= 1_500_000,
                      let saved = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let envelope = saved["envelope"] as? [String: Any] else { throw CocoaError(.coderReadCorrupt) }
                input["envelope"] = envelope
                syncStatus = "正在解密连接配置…"
                let result = try await DeviceTerminalBackupCrypto.run(input)
                try check()
                guard configuration == local else { throw HakoError(message: "本机连接已改变，请重新拉取，尚未覆盖本机配置。") }
                let payload = try JSONDecoder().decode(DeviceTerminalBackupPayload.self, from: JSONSerialization.data(withJSONObject: result))
                try save(payload.importing(into: local))
                syncStatus = "已从后台导入 \(payload.connections.count) 个连接"
            }
        } catch let failure as ServerHTTPError {
            let message: String
            if failure.code == "connection_backup_not_found" {
                message = "后台还没有当前设备的连接备份，请先在这里或 Sora Web 保存。"
            } else if failure.code == "agent_not_found" {
                message = "Hako 服务中未登记当前目标设备，请核对所选设备。"
            } else if failure.status == 404 {
                message = "当前服务尚未开放原生登录的连接备份接口；Sora Web 的备份仍可使用，请部署新版服务端。"
            } else { message = failure.localizedDescription }
            syncStatus = message
            throw HakoError(message: message)
        } catch {
            syncStatus = error is CancellationError ? "操作已取消，本机配置未覆盖" : "备份操作未完成，本机连接已保留"
            throw error
        }
    }

    func saveConnection(_ value: DeviceSSHConnection, asDefault: Bool) throws {
        guard value.isValid else { throw CocoaError(.coderInvalidValue) }
        var next = configuration
        if let index = next.connections.firstIndex(where: { $0.id == value.id }) {
            next.connections[index] = value
        } else { next.connections.append(value) }
        if asDefault || next.defaultID == nil { next.defaultID = value.id }
        else if next.defaultID == value.id {
            next.defaultID = next.connections.first(where: { $0.id != value.id })?.id ?? value.id
        }
        try save(next)
    }

    func setDefault(_ id: UUID) throws {
        var next = configuration; next.defaultID = id; try save(next)
    }

    func deleteConnection(_ id: UUID) throws {
        var next = configuration
        next.connections.removeAll { $0.id == id }
        next.accountPasswords.removeAll { $0.target.connectionID == id }
        if next.defaultID == id { next.defaultID = next.connections.first?.id }
        try save(next)
    }

    @discardableResult func open(_ connection: DeviceSSHConnection, newSession: Bool = false) -> DeviceSSHSession? {
        error = nil
        guard connection.canConnect else { error = "请补充此连接的 SSH 登录凭据。"; return nil }
        if !newSession, let current = selected, current.connection.id == connection.id, current.isLive { return current }
        if !newSession, let existing = liveSessions.last(where: { $0.connection.id == connection.id }) { selectedID = existing.id; return existing }
        guard liveSessions.count < 8 else { error = "当前设备最多同时打开 8 个终端会话。"; return nil }
        let retired = sessions.filter { !$0.isLive }.map(\.id)
        sessions.removeAll { retired.contains($0.id) }; retired.forEach { observers.removeValue(forKey: $0) }
        let ordinal = (nextOrdinals[connection.id] ?? 0) + 1; nextOrdinals[connection.id] = ordinal
        let session = DeviceSSHSession(connection: connection, ordinal: ordinal)
        sessions.append(session); selectedID = session.id
        observers[session.id] = session.terminal.objectWillChange
            .debounce(for: .milliseconds(15), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.revision &+= 1 }
        session.terminal.connect(agentID: agentID, credentials: connection.credentials, powerShell: connection.isPowerShell)
        return session
    }

    func reconnect(_ session: DeviceSSHSession) {
        var credentials = session.connection.credentials
        if let saved = configuration.connections.first(where: { $0.id == session.connection.id }),
           saved.credentials.host == credentials.host, saved.credentials.port == credentials.port {
            credentials.fingerprint = saved.credentials.fingerprint
        }
        session.terminal.disconnect()
        session.setFingerprint(credentials.fingerprint)
        session.terminal.connect(agentID: agentID, credentials: credentials, powerShell: session.connection.isPowerShell)
    }

    func trust(_ fingerprint: String, session: DeviceSSHSession) throws {
        guard session.terminal.pendingHostKey == fingerprint, DeviceSSHCredentials.validFingerprint(fingerprint),
              var connection = configuration.connections.first(where: { $0.id == session.connection.id }) else {
            throw CocoaError(.coderInvalidValue)
        }
        // A configuration edited while a session was opening must not receive
        // a host key belonging to its previous endpoint.
        guard connection.credentials.host == session.connection.credentials.host,
              connection.credentials.port == session.connection.credentials.port else { throw CocoaError(.coderInvalidValue) }
        connection.credentials.fingerprint = fingerprint
        try saveConnection(connection, asDefault: configuration.defaultID == connection.id)
        reconnect(session)
    }

    func close(_ id: UUID) {
        sessions.first { $0.id == id }?.terminal.disconnect()
        sessions.removeAll { $0.id == id }; observers.removeValue(forKey: id)
        error = nil
        if selectedID == id { selectedID = liveSessions.last?.id ?? sessions.last?.id }
        revision &+= 1
    }

    func disconnectAll() {
        sessions.forEach { $0.terminal.disconnect() }
        sessions.removeAll(); observers.removeAll(); selectedID = nil; revision &+= 1
    }

    func passwordTarget(for session: DeviceSSHSession) -> DeviceSSHPasswordTarget? {
        guard !session.connection.isPowerShell else { return nil }
        guard let prompt = session.terminal.passwordPrompt else { return nil }
        if let override = session.terminal.passwordTargetOverride { return override }
        var connection = session.connection
        connection.credentials.fingerprint = session.fingerprint
        return prompt.target(connection: connection)
    }

    func fingerprint(for session: DeviceSSHSession) -> String {
        session.fingerprint
    }

    func passwordTargets(for session: DeviceSSHSession, prompt: DeviceSSHPasswordPrompt) -> [DeviceSSHPasswordTarget] {
        configuration.passwordTargets(connection: session.connection, fingerprint: session.fingerprint, prompt: prompt)
    }

    @discardableResult func submitSavedPassword(_ target: DeviceSSHPasswordTarget, session: DeviceSSHSession,
                                                promptID: UUID) -> Bool {
        guard session.terminal.connected, let prompt = session.terminal.passwordPrompt, prompt.id == promptID,
              passwordTargets(for: session, prompt: prompt).contains(target), let password = password(for: target) else { return false }
        return session.terminal.submitPassword(password, promptID: promptID)
    }

    func password(for target: DeviceSSHPasswordTarget) -> String? {
        if let value = configuration.accountPasswords.last(where: { $0.target == target }) { return value.password }
        guard let connection = configuration.connections.first(where: { $0.id == target.connectionID }),
              connection.credentials.host == target.host, connection.credentials.port == target.port,
              connection.credentials.username == target.username, connection.credentials.fingerprint == target.fingerprint,
              connection.credentials.authentication == .password,
              DeviceSSHAccountPassword.validPassword(connection.credentials.password) else { return nil }
        return connection.credentials.password
    }

    func saveAccountPassword(target: DeviceSSHPasswordTarget, password: String) throws {
        guard target.isValid, DeviceSSHAccountPassword.validPassword(password) else { throw CocoaError(.coderInvalidValue) }
        var next = configuration
        next.accountPasswords.removeAll { $0.target == target }
        next.accountPasswords.append(.init(target: target, password: password))
        try save(next)
    }
}

// Keep sessions independently of the workspace's presentation lifetime, including
// returning to the device, switching devices or briefly backgrounding the app.
// A paired session follows the local profile independently of server logins.
@MainActor final class DeviceSSHTerminalRegistry {
    static let shared = DeviceSSHTerminalRegistry()
    private var stores: [String: DeviceSSHTerminalStore] = [:]
    private var subscriptions: Set<AnyCancellable> = []
    private var context = DeviceManagementClient.shared.requestContext
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    private init() {
        NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification).sink { [weak self] _ in
            Task { @MainActor in self?.beginBackgroundTime() }
        }.store(in: &subscriptions)
        NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification).sink { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                self.endBackgroundTime()
                self.stores.values.flatMap(\.liveSessions).forEach { $0.terminal.checkConnection() }
            }
        }.store(in: &subscriptions)
        DeviceManagementClient.shared.objectWillChange.sink { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let next = DeviceManagementClient.shared.requestContext
                if self.context != next { self.disconnectAll(); self.stores.removeAll(); self.context = next }
            }
        }.store(in: &subscriptions)
    }
    func store(agentID: String, account: String) -> DeviceSSHTerminalStore {
        let access = AuthenticatedServerService.shared
        let key = agentID + "\n" + account + "\n" + access.serverURL + "\n" + access.username
        if let value = stores[key] { return value }
        let value = DeviceSSHTerminalStore(agentID: agentID, account: account); stores[key] = value; return value
    }
    private func beginBackgroundTime() {
        guard backgroundTask == .invalid, stores.values.contains(where: { !$0.liveSessions.isEmpty }) else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "SSH sessions") { [weak self] in
            self?.endBackgroundTime()
        }
    }
    private func endBackgroundTime() {
        guard backgroundTask != .invalid else { return }
        let task = backgroundTask; backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(task)
    }
    private func disconnectAll() { endBackgroundTime(); stores.values.forEach { $0.disconnectAll() } }
}
