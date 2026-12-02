import Foundation

struct HakoRouteApplication: Equatable, Identifiable, Sendable {
    let id: String
    let title: String
}

enum HakoRouteTokenError: LocalizedError {
    case declaration, record, unknown, missing, pending, conflict, invalidToken
    var errorDescription: String? {
        switch self {
        case .declaration: "路由应用声明无效或 App ID 重复。"
        case .record: "无法读取或确认主应用路由凭据，原数据已保留。"
        case .unknown: "此路由 App ID 未向主应用注册，请重新选择。"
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
    }
    struct State: Codable, Equatable {
        var version = 1
        var entries: [String: Entry] = [:]
        var pending: Pending?
    }
    private let readData: () throws -> Data?
    private let saveData: (Data) throws -> Void
    private let declarations: () throws -> [HakoRouteApplication]
    private let lock = NSRecursiveLock()
    static let didSave = Notification.Name("hako.route-tokens.saved")

    init(read: @escaping () throws -> Data?, save: @escaping (Data) throws -> Void,
         declarations: @escaping () throws -> [HakoRouteApplication]) {
        readData = read; saveData = save; self.declarations = declarations
    }
    static func validate(_ definitions: [HakoRouteApplication]) throws -> [HakoRouteApplication] {
        var ids = Set<String>()
        for definition in definitions {
            guard !definition.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  definition.id.range(of: "^[A-Za-z0-9_-]{1,128}$", options: .regularExpression) != nil,
                  ids.insert(definition.id).inserted else { throw HakoRouteTokenError.declaration }
        }
        return definitions.sorted { $0.id < $1.id }
    }
    func definitions() throws -> [HakoRouteApplication] { try Self.validate(declarations()) }
    func snapshot() throws -> State {
        lock.lock(); defer { lock.unlock() }
        guard let data = try readData() else { return State() }
        guard let state = try? JSONDecoder().decode(State.self, from: data), state.version == 1,
              state.entries.values.allSatisfy({ Self.validToken($0.token) }),
              state.pending.map({ !$0.id.isEmpty && !$0.scope.isEmpty && !$0.tokens.isEmpty && $0.tokens.values.allSatisfy(Self.validToken) }) ?? true
        else { throw HakoRouteTokenError.record }
        return state
    }
    func read(_ appID: String) throws -> Entry? {
        guard try definitions().contains(where: { $0.id == appID }) else { throw HakoRouteTokenError.unknown }
        return try snapshot().entries[appID]
    }
    func token(_ appID: String) throws -> String {
        guard let entry = try read(appID) else { throw HakoRouteTokenError.missing }
        return entry.token
    }
    func prepare(scope: String, baseline: String, proposed: String, tokens: [String: String]) throws -> Pending {
        lock.lock(); defer { lock.unlock() }
        var state = try snapshot()
        guard state.pending == nil else { throw HakoRouteTokenError.pending }
        let ids = Set(try definitions().map(\.id))
        guard !scope.isEmpty, !tokens.isEmpty, Set(tokens.keys).isSubset(of: ids) else { throw HakoRouteTokenError.unknown }
        guard tokens.values.allSatisfy(Self.validToken) else { throw HakoRouteTokenError.invalidToken }
        let pending = Pending(id: UUID().uuidString.lowercased(), scope: scope, baseline: baseline,
                              proposed: proposed, before: state.entries, tokens: tokens)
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
