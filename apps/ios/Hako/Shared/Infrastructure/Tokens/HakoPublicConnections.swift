import Foundation

struct HakoPublicConnection: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString.lowercased()
    var name = ""
    var address = ""

    var displayLabel: String { Self.connectionLabel(name: name, address: address) }
    static func connectionLabel(name: String, address: String) -> String {
        guard let url = URL(string: address), let host = url.host, !host.isEmpty else { return name }
        let authority = (host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host)
            + (url.port.map { ":\($0)" } ?? "")
        return name + " · " + authority
    }

    func normalized() throws -> Self {
        var value = self
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, id.count <= 128, !value.name.isEmpty, value.name.count <= 128,
              !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }),
              var parts = URLComponents(string: text), parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty, parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              !parts.path.contains("\\"),
              !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw HakoPublicConnectionError.invalidAddress
        }
        parts.scheme = "https"; parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        while parts.path.hasSuffix("/") { parts.path.removeLast() }
        guard let url = parts.url else { throw HakoPublicConnectionError.invalidAddress }
        value.address = url.absoluteString
        return value
    }
}

enum HakoPublicConnectionError: LocalizedError {
    case invalidAddress, record, missing, duplicate, activeRemoval
    var errorDescription: String? {
        switch self {
        case .invalidAddress: "请填写名称及有效的 HTTPS 公网地址，不包含账号、密码、查询参数或片段。"
        case .record: "无法读取或确认共用公网地址，请重新读取后核对。"
        case .missing: "请先在主应用「公网连接管理」中添加并选择公网地址。"
        case .duplicate: "此公网地址已添加。"
        case .activeRemoval: "请先切换到其他地址，再删除当前使用的地址。"
        }
    }
}

/// Public endpoints and their selection are independent of Caddy's token journal.
final class HakoPublicConnectionVault: @unchecked Sendable {
    struct State: Codable, Equatable, Sendable {
        var version = 1
        var addresses: [HakoPublicConnection] = []
        var selectedID: String?
        var selected: HakoPublicConnection? { addresses.first { $0.id == selectedID } }
    }
    static let didSave = Notification.Name("hako.public-connections.saved")
    private let lock = NSRecursiveLock()
    private let readData: () throws -> Data?
    private let saveData: (Data) throws -> Void

    init(read: @escaping () throws -> Data?, save: @escaping (Data) throws -> Void) {
        readData = read; saveData = save
    }
    func snapshot() throws -> State {
        lock.lock(); defer { lock.unlock() }
        guard let data = try readData() else { return State() }
        let state: State
        do { state = try JSONDecoder().decode(State.self, from: data) }
        catch { throw HakoPublicConnectionError.record }
        guard state.version == 1,
              Set(state.addresses.map(\.id)).count == state.addresses.count,
              Set(state.addresses.map(\.address)).count == state.addresses.count,
              state.addresses.allSatisfy({ (try? $0.normalized()) == $0 }),
              state.addresses.isEmpty ? state.selectedID == nil : state.selected != nil else {
            throw HakoPublicConnectionError.record
        }
        return state
    }
    func current() throws -> HakoPublicConnection {
        guard let entry = try snapshot().selected else { throw HakoPublicConnectionError.missing }
        return entry
    }
    func currentURL() throws -> URL {
        guard let url = URL(string: try current().address) else { throw HakoPublicConnectionError.missing }
        return url
    }
    func save(_ address: HakoPublicConnection) throws {
        try update { state in
            let value = try address.normalized()
            guard !state.addresses.contains(where: { $0.id != value.id && $0.address == value.address }) else {
                throw HakoPublicConnectionError.duplicate
            }
            if let index = state.addresses.firstIndex(where: { $0.id == value.id }) { state.addresses[index] = value }
            else { state.addresses.append(value) }
            if state.selectedID == nil { state.selectedID = value.id }
        }
    }
    func select(_ id: String) throws {
        try update { state in
            guard state.addresses.contains(where: { $0.id == id }) else { throw HakoPublicConnectionError.missing }
            state.selectedID = id
        }
    }
    func remove(_ id: String) throws {
        try update { state in
            guard state.selectedID != id || state.addresses.count <= 1 else { throw HakoPublicConnectionError.activeRemoval }
            state.addresses.removeAll { $0.id == id }
            if state.addresses.isEmpty { state.selectedID = nil }
        }
    }
    private func update(_ change: (inout State) throws -> Void) throws {
        lock.lock()
        do {
            let before = try snapshot()
            var state = before
            try change(&state)
            guard state != before else { lock.unlock(); return }
            let data = try JSONEncoder().encode(state)
            try saveData(data)
            guard try readData() == data else { throw HakoPublicConnectionError.record }
            lock.unlock()
        } catch { lock.unlock(); throw error }
        NotificationCenter.default.post(name: Self.didSave, object: nil)
    }
}
