import Foundation

struct HakoRouteName: Codable, Equatable, Sendable {
    let id: String
    let name: String
}

/// Names are display metadata; only stable English IDs participate in routing.
struct HakoRouteIdentity: Codable, Equatable, Sendable {
    let application: HakoRouteName
    let service: HakoRouteName
    var instance: HakoRouteName? = nil
    var includesServiceID = false
    var serviceOrder = 0
    /// Preserve identifiers assigned by an external service, including their case.
    var usesAssignedInstanceID: Bool? = nil

    var appID: String {
        ([application.id] + (includesServiceID ? [service.id] : []) + (instance.map { [$0.id] } ?? []))
            .joined(separator: "-")
    }

    func validated() throws -> Self {
        for value in [application, service] {
            guard value.id.range(of: "^[a-z][a-z0-9_-]{0,63}$", options: .regularExpression) == value.id.startIndex..<value.id.endIndex,
                  !value.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw HakoRouteTokenError.invalidIdentity
            }
        }
        if let instance {
            let pattern = usesAssignedInstanceID == true ? "^[A-Za-z0-9_-]+$" : "^[a-z][a-z0-9_-]{0,63}$"
            guard instance.id.range(of: pattern, options: .regularExpression) == instance.id.startIndex..<instance.id.endIndex,
                  !instance.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw HakoRouteTokenError.invalidIdentity
            }
        }
        try HakoRouteTokenVault.validateAppID(appID)
        return self
    }

    func definition(iconAsset: String? = nil) throws -> HakoRouteApplication {
        let identity = try validated()
        return HakoRouteApplication(id: appID, title: service.name, iconAsset: iconAsset, child: identity)
    }
}

struct HakoRouteApplication: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let title: String
    var iconAsset: String? = nil
    var child: HakoRouteIdentity? = nil
    var requiresToken = true
}

struct HakoRouteApplicationGroup: Identifiable, Equatable {
    let id: String
    let title: String
    let iconAsset: String?
    let definitions: [HakoRouteApplication]

    static func groups(_ definitions: [HakoRouteApplication]) -> [Self] {
        let grouped = Dictionary(grouping: definitions) { $0.child?.application.id ?? "caddy" }
        return grouped.keys.sorted { lhs, rhs in
            if lhs == "caddy" { return false }
            if rhs == "caddy" { return true }
            return lhs < rhs
        }.map { id in
            let values = grouped[id]!.sorted { $0.id < $1.id }
            return Self(id: id, title: values.first?.child?.application.name ?? "Caddy",
                        iconAsset: values.compactMap(\.iconAsset).first, definitions: values)
        }
    }
}

enum HakoRouteTokenError: LocalizedError {
    case declaration, record, invalidAppID, invalidIdentity, duplicateInstance, missing, pending, conflict, invalidToken
    var errorDescription: String? {
        switch self {
        case .declaration: "路由应用声明无效或 App ID 重复。"
        case .record: "无法读取或确认主应用路由凭据，原数据已保留。"
        case .invalidAppID: "App ID 须为 1～128 位字母、数字、下划线或短横线。"
        case .invalidIdentity: "请填写实例名称和英文实例 ID；ID 须以小写英文字母开头，仅含小写字母、数字、短横线或下划线，最多 64 位。"
        case .duplicateInstance: "此英文实例 ID 已被同一子应用的其他实例使用，请使用不同的 ID。"
        case .missing: "尚未配置路由 Token，请先在 Caddy 反向代理页面生成并应用。"
        case .pending: "有路由凭据更新尚未完成，请返回对应 Caddy 页面核查并恢复。"
        case .conflict: "路由凭据或待执行记录已变化，请重新读取后核对。"
        case .invalidToken: "路由 Token 不可为空、超过 4096 字节，或包含控制字符、花括号及反引号。"
        }
    }
}

/// A complete active set and its recovery journal share one atomic Keychain item.
/// Pending values are never returned to request builders before Caddy succeeds.
final class HakoRouteTokenVault: @unchecked Sendable {
    struct Entry: Codable, Equatable, Sendable {
        let token: String
        let updatedAt: Date
    }
    struct Pending: Codable, Equatable, Sendable {
        enum Phase: String, Codable { case prepared, dispatched, reloaded }
        let id: String
        let scope: String
        let baseline: String
        let proposed: String
        let before: [String: Entry]
        let tokens: [String: String]
        var phase: Phase = .prepared
        var applications: [HakoRouteApplication]? = nil
    }
    struct Registration: Codable, Equatable, Sendable {
        enum Source: String, Codable { case child, caddy }
        let source: Source
        let owner: String
        let applications: [HakoRouteApplication]
    }
    struct State: Codable, Equatable {
        var version = 1
        var entries: [String: Entry] = [:]
        var pending: Pending?
        var registrations: [Registration]? = nil
    }
    private let readData: () throws -> Data?
    private let saveData: (Data) throws -> Void
    private let lock = NSRecursiveLock()
    static let didSave = Notification.Name("hako.route-tokens.saved")

    init(read: @escaping () throws -> Data?, save: @escaping (Data) throws -> Void) {
        readData = read; saveData = save
    }
    static func validate(_ definitions: [HakoRouteApplication]) throws -> [HakoRouteApplication] {
        var ids = Set<String>()
        for definition in definitions {
            guard !definition.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  validAppID(definition.id),
                  ids.insert(definition.id).inserted else { throw HakoRouteTokenError.declaration }
            if let child = definition.child {
                guard try child.validated().appID == definition.id else { throw HakoRouteTokenError.declaration }
            }
        }
        return definitions.sorted { $0.id < $1.id }
    }
    static func validateAppID(_ appID: String) throws {
        guard validAppID(appID) else { throw HakoRouteTokenError.invalidAppID }
    }
    private static func validAppID(_ appID: String) -> Bool {
        appID.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) == appID.startIndex..<appID.endIndex
    }
    func definitions() throws -> [HakoRouteApplication] {
        let registrations = try snapshot().registrations ?? []
        var values: [String: HakoRouteApplication] = [:]
        for registration in registrations.filter({ $0.source == .caddy }).sorted(by: { $0.owner < $1.owner }) {
            for definition in registration.applications {
                var value = definition
                value.requiresToken = value.requiresToken || values[value.id]?.requiresToken == true
                values[value.id] = value
            }
        }
        for registration in registrations where registration.source == .child {
            for definition in registration.applications {
                var value = definition
                if let caddy = values[value.id] { value.requiresToken = caddy.requiresToken }
                values[value.id] = value
            }
        }
        return values.values.sorted { $0.id < $1.id }
    }
    func snapshot() throws -> State {
        lock.lock(); defer { lock.unlock() }
        guard let data = try readData() else { return State() }
        guard let state = try? JSONDecoder().decode(State.self, from: data), state.version == 1,
              state.entries.keys.allSatisfy(Self.validAppID), state.entries.values.allSatisfy({ Self.validToken($0.token) }),
              state.pending.map({ !$0.id.isEmpty && !$0.scope.isEmpty && $0.tokens.keys.allSatisfy(Self.validAppID) && $0.tokens.values.allSatisfy(Self.validToken) }) ?? true
        else { throw HakoRouteTokenError.record }
        var owners = Set<String>()
        var childIDs = Set<String>()
        for registration in state.registrations ?? [] {
            guard !registration.owner.isEmpty,
                  owners.insert(registration.source.rawValue + ":" + registration.owner).inserted else { throw HakoRouteTokenError.record }
            _ = try Self.validate(registration.applications)
            guard registration.applications.allSatisfy({ ($0.child != nil) == (registration.source == .child) }) else {
                throw HakoRouteTokenError.record
            }
            if registration.source == .child {
                for definition in registration.applications {
                    guard childIDs.insert(definition.id).inserted else { throw HakoRouteTokenError.record }
                }
            }
        }
        if let pending = state.pending, let applications = pending.applications {
            _ = try Self.validate(applications)
            guard applications.allSatisfy({ $0.child == nil }), Set(pending.tokens.keys).isSubset(of: Set(applications.map(\.id))) else {
                throw HakoRouteTokenError.record
            }
        }
        return state
    }
    func read(_ appID: String) throws -> Entry? {
        try Self.validateAppID(appID)
        return try snapshot().entries[appID]
    }
    func token(_ appID: String) throws -> String {
        guard let entry = try read(appID) else { throw HakoRouteTokenError.missing }
        return entry.token
    }
    /// Saves registration and the child configuration together, restoring the registry on a failed child save.
    /// Owners use the child's stable local record ID, so editing an English ID replaces its previous routes.
    func registerChild(owner: String, applications: [HakoRouteApplication], saveConfiguration: () throws -> Void = {}) throws {
        lock.lock(); defer { lock.unlock() }
        let before = try snapshot()
        guard before.pending == nil else { throw HakoRouteTokenError.pending }
        let applications = try Self.validate(applications)
        guard !owner.isEmpty, applications.allSatisfy({ $0.child != nil }) else { throw HakoRouteTokenError.declaration }
        let claimed = Set((before.registrations ?? []).filter { $0.source == .child && $0.owner != owner }.flatMap(\.applications).map(\.id))
        guard applications.allSatisfy({ !claimed.contains($0.id) }) else { throw HakoRouteTokenError.duplicateInstance }
        var next = before
        var registrations = (before.registrations ?? []).filter { !($0.source == .child && $0.owner == owner) }
        if !applications.isEmpty { registrations.append(.init(source: .child, owner: owner, applications: applications)) }
        next.registrations = registrations
        try persist(next)
        do { try saveConfiguration() }
        catch {
            do { try persist(before) } catch { throw HakoRouteTokenError.conflict }
            throw error
        }
        NotificationCenter.default.post(name: Self.didSave, object: nil)
    }

    /// Remove selected local registrations and credentials in one verified write.
    func removeApplications(_ appIDs: Set<String>) throws {
        guard !appIDs.isEmpty else { return }
        for appID in appIDs { try Self.validateAppID(appID) }
        lock.lock(); defer { lock.unlock() }
        let before = try snapshot()
        guard before.pending == nil else { throw HakoRouteTokenError.pending }
        var next = before
        for appID in appIDs { next.entries[appID] = nil }
        next.registrations = (before.registrations ?? []).compactMap { registration in
            let applications = registration.applications.filter { !appIDs.contains($0.id) }
            return applications.isEmpty ? nil : Registration(source: registration.source, owner: registration.owner, applications: applications)
        }
        guard next != before else { return }
        try persist(next)
        NotificationCenter.default.post(name: Self.didSave, object: nil)
    }

    func prepare(scope: String, baseline: String, proposed: String, tokens: [String: String],
                 applications: [HakoRouteApplication]? = nil) throws -> Pending {
        lock.lock(); defer { lock.unlock() }
        var state = try snapshot()
        guard state.pending == nil else { throw HakoRouteTokenError.pending }
        guard !scope.isEmpty else { throw HakoRouteTokenError.record }
        for appID in tokens.keys { try Self.validateAppID(appID) }
        guard tokens.values.allSatisfy(Self.validToken) else { throw HakoRouteTokenError.invalidToken }
        let definitions = try Self.validate(applications ?? tokens.keys.sorted().map { .init(id: $0, title: $0) })
        guard definitions.allSatisfy({ $0.child == nil }), Set(tokens.keys).isSubset(of: Set(definitions.map(\.id))) else {
            throw HakoRouteTokenError.declaration
        }
        var pending = Pending(id: UUID().uuidString.lowercased(), scope: scope, baseline: baseline,
                              proposed: proposed, before: state.entries, tokens: tokens)
        pending.applications = definitions
        state.pending = pending
        try persist(state)
        return pending
    }
    func mark(_ id: String, phase: Pending.Phase) throws {
        lock.lock(); defer { lock.unlock() }
        var state = try snapshot()
        guard var pending = state.pending, pending.id == id, state.entries == pending.before else { throw HakoRouteTokenError.conflict }
        pending.phase = phase; state.pending = pending
        try persist(state)
    }
    func commit(_ id: String, now: Date = .now) throws {
        lock.lock(); defer { lock.unlock() }
        var state = try snapshot()
        guard let pending = state.pending, pending.id == id, pending.phase == .reloaded,
              state.entries == pending.before else { throw HakoRouteTokenError.conflict }
        // Older pending operations lack provenance. They must be handled manually, not silently migrated.
        guard let applications = pending.applications else { throw HakoRouteTokenError.record }
        var registrations = state.registrations ?? []
        let previous = registrations.filter { $0.source == .caddy && $0.owner == pending.scope }.flatMap(\.applications)
        registrations.removeAll { $0.source == .caddy && $0.owner == pending.scope }
        if !applications.isEmpty { registrations.append(.init(source: .caddy, owner: pending.scope, applications: applications)) }
        let authenticated = Set(registrations.filter { $0.source == .caddy }.flatMap(\.applications).filter(\.requiresToken).map(\.id))
        for definition in previous + applications where !authenticated.contains(definition.id) { state.entries[definition.id] = nil }
        state.registrations = registrations
        for (appID, token) in pending.tokens where state.entries[appID]?.token != token {
            state.entries[appID] = Entry(token: token, updatedAt: now)
        }
        state.pending = nil
        try persist(state)
        NotificationCenter.default.post(name: Self.didSave, object: nil)
    }
    /// Only call after positively confirming the remote operation did not write.
    func discardUnwritten(_ id: String) throws {
        lock.lock(); defer { lock.unlock() }
        var state = try snapshot()
        guard let pending = state.pending, pending.id == id, pending.phase != .reloaded,
              state.entries == pending.before else { throw HakoRouteTokenError.conflict }
        state.pending = nil
        try persist(state)
    }
    private func persist(_ state: State) throws {
        let data = try JSONEncoder().encode(state)
        try saveData(data)
        guard try readData() == data else { throw HakoRouteTokenError.record }
    }
    private static func validToken(_ token: String) -> Bool {
        !token.isEmpty && token.utf8.count <= 4096 &&
            !token.unicodeScalars.contains { $0.value < 32 || $0.value == 127 } &&
            !token.contains { "{}`".contains($0) }
    }
}
