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

    init(agentID: String, account: String, storage: (any SecretStorage)? = nil) {
        self.agentID = agentID; self.account = account
        self.storage = storage ?? SecureStorage.namespace("me.stackli.hako.devices.ssh.connections")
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
        session.terminal.connect(agentID: agentID, credentials: connection.credentials, authentication: AuthenticatedServerService.shared)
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
        session.terminal.connect(agentID: agentID, credentials: credentials, authentication: AuthenticatedServerService.shared)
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
// Account/server changes still close every session.
@MainActor final class DeviceSSHTerminalRegistry {
    static let shared = DeviceSSHTerminalRegistry()
    private var stores: [String: DeviceSSHTerminalStore] = [:]
    private var subscriptions: Set<AnyCancellable> = []
    private var context = AuthenticatedServerService.shared.requestContext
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
        AuthenticatedServerService.shared.changes.sink { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                let next = AuthenticatedServerService.shared.requestContext
                if self.context != next { self.disconnectAll(); self.stores.removeAll(); self.context = next }
            }
        }.store(in: &subscriptions)
    }
    func store(agentID: String, account: String) -> DeviceSSHTerminalStore {
        let key = agentID + "\n" + account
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
