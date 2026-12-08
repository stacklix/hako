import Foundation

struct RouterFailure: LocalizedError, Sendable {
    let message: String
    var outcomeUnknown = false
    var errorDescription: String? { message }
    static let incompatible = Self(message: "路由器返回的数据格式不受支持，请核对型号和固件。")
}

enum RouterLoginSession {
    enum Failure: String, Error, Sendable {
        case missing = "缺少 stok 字段"
        case type = "stok 不是字符串"
        case empty = "stok 解码后为空"
        case length = "stok 超过会话长度上限"
        case encoding = "stok 的百分号编码或 UTF-8 无效"
    }

    static func decode(_ value: Any?) throws -> String {
        guard let value else { throw Failure.missing }
        guard let raw = value as? String else { throw Failure.type }
        // Bound work before decoding; the session is an opaque UTF-8 string,
        // never a header or an unescaped URL path. Do not impose an ASCII alphabet.
        guard raw.utf8.count <= 36_864 else { throw Failure.length }
        // Target firmware: slpParseJSON's reviver decodes string values (keeping
        // the original on failure), then $.auth explicitly decodes stok again.
        let parsed = raw.removingPercentEncoding ?? raw
        guard let token = parsed.removingPercentEncoding else { throw Failure.encoding }
        guard !token.isEmpty else { throw Failure.empty }
        guard token.utf8.count <= 4_096 else { throw Failure.length }
        return token
    }

    static func metadata(_ value: Any?) -> String {
        guard let value else { return "JSON 类型：缺失" }
        if let raw = value as? String { return "JSON 类型：字符串；原始 UTF-8 字节数：\(raw.utf8.count)" }
        let type = value is NSNull ? "null" : value is [String: Any] ? "对象" : value is [Any] ? "数组" : value is NSNumber ? "数字或布尔值" : "其他"
        return "JSON 类型：\(type)"
    }
}

struct RouterHeader: Codable, Equatable, Identifiable, Sendable {
    var id = UUID().uuidString
    var name = ""
    var value = ""
}

struct RouterConnection: Codable, Equatable, Sendable {
    var routeIdentity: HakoRouteIdentity {
        HakoRouteIdentity(application: .init(id: "router", name: "路由器"), service: .init(id: "api", name: "路由器 API"))
    }
    func routeDefinitions() throws -> [HakoRouteApplication] { [try routeIdentity.definition(iconAsset: "RouterIcon")] }
    var address = ""
    var password = ""
    var localAddress: String?
    var headers: [RouterHeader]?
    var localHeaders: [RouterHeader]?
    var localUsesProxy: Bool?
    var publicEnabled: Bool?
    var routeAuthenticationEnabled: Bool?
    var usesPublicConnection: Bool { publicEnabled ?? !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    var hasEnabledEndpoint: Bool { usesPublicConnection || !(localAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// Restrict a settings test to its tab; never select the other address.
    func forConnectionTest(local: Bool) throws -> Self {
        var result = self
        if local {
            guard !(localAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw RouterFailure(message: "请先填写内网访问地址。")
            }
            result.localUsesProxy = localUsesProxy == true && !usesPublicConnection
            result.publicEnabled = false
            result.address = ""
            result.headers = nil
        } else {
            guard usesPublicConnection else { throw RouterFailure(message: "请先开启公网连接。") }
            result.localAddress = nil
            result.localHeaders = nil
            result.localUsesProxy = false
        }
        return try result.normalized()
    }
    func accessPresentation(route: RouterRoute?, publicConnection: HakoPublicConnection?) -> RouterAccessPresentation {
        if route == .local || route == .frp || !usesPublicConnection {
            return .init(address: localAddress ?? "", title: route.map { HakoPublicConnection.connectionLabel(name: $0.title, address: localAddress ?? "") })
        }
        return .init(address: publicConnection?.address ?? "",
                     title: publicConnection?.displayLabel ?? "尚未选择公网入口")
    }
    static let reservedHeaderNames: Set<String> = ["host", "content-length", "content-type", "accept", "referer", "connection", "transfer-encoding", "cookie", "x-proxy"]
    static func decodeStored(_ data: Data?) throws -> Self? {
        guard let data else { return nil }
        return try JSONDecoder().decode(Self.self, from: data)
    }
    func normalized() throws -> Self {
        guard !password.isEmpty, password.utf16.count <= 64, !password.contains(where: { $0.isNewline }) else {
            throw RouterFailure(message: "请填写有效的路由器管理员密码。")
        }
        var result = self
        // The public address is supplied by the host when an operation selects it.
        if !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if usesPublicConnection { result.address = try Self.normalizeAddress(address) }
        } else { result.address = "" }
        if let localAddress, !localAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.localAddress = try Self.normalizeAddress(localAddress)
        } else { result.localAddress = nil }
        guard result.hasEnabledEndpoint || publicEnabled == false else {
            throw RouterFailure(message: "请至少启用公网连接，或填写内网访问地址。")
        }
        guard localUsesProxy != true || result.localAddress != nil else {
            throw RouterFailure(message: "使用内网代理前，请填写内网访问地址。")
        }
        if usesPublicConnection { result.headers = try headers.map(Self.normalizedHeaders) }
        result.localHeaders = try localHeaders.map(Self.normalizedHeaders)
        return result
    }
    private static func normalizedHeaders(_ headers: [RouterHeader]) throws -> [RouterHeader] {
        let allowed = CharacterSet(charactersIn: "!#$%&'*+-.^_`|~0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ")
        var seen = Set<String>()
        var result: [RouterHeader] = []
        for var header in headers {
            header.name = header.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if header.name.isEmpty && header.value.isEmpty { continue }
            guard !header.name.isEmpty, header.name.unicodeScalars.allSatisfy(allowed.contains),
                  !reservedHeaderNames.contains(header.name.lowercased()), seen.insert(header.name.lowercased()).inserted,
                  !header.value.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
                throw RouterFailure(message: "自定义请求头名称无效、重复或与内置请求头冲突；值不能包含换行或控制字符。")
            }
            result.append(header)
        }
        return result
    }
    private static func normalizeAddress(_ address: String) throws -> String {
        guard var url = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme),
              let host = url.host, !host.isEmpty, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil,
              !url.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else {
            throw RouterFailure(message: "请填写完整的路由器 HTTP/HTTPS 访问地址，不含账号、查询参数或片段。")
        }
        url.scheme = scheme
        while url.path.hasSuffix("/") { url.path.removeLast() }
        guard let value = url.url else { throw RouterFailure(message: "路由器访问地址无效。") }
        return value.absoluteString
    }
}

struct RouterAccessPresentation: Equatable {
    let address: String
    let title: String?
}

enum RouterRoute: String, Codable, CaseIterable, Sendable {
    case direct, local, internet, frp, sora
    var title: String {
        switch self {
        case .direct: "直接访问"
        case .local: "内网直连"
        case .internet: "公网连接"
        case .frp: "FRP / SOCKS5"
        case .sora: "Sora（历史）"
        }
    }
    func displayTitle(publicName: String?) -> String {
        self == .internet ? (publicName ?? title) : title
    }
}

enum RouterAddress {
    static func ipv4(_ text: String) -> UInt32? {
        let parts = text.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 4 else { return nil }
        var result: UInt32 = 0
        for part in parts {
            guard !part.isEmpty, part.count == 1 || part.first != "0",
                  part.utf8.allSatisfy({ (48...57).contains($0) }), let byte = UInt8(part) else { return nil }
            result = (result << 8) | UInt32(byte)
        }
        return result
    }

    static func isPrivate(_ ip: UInt32) -> Bool {
        ip >> 24 == 10 || ip >> 20 == 0xAC1 || ip >> 16 == 0xC0A8
    }

    static func mac(_ text: String) throws -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ":", with: "-").uppercased()
        let parts = value.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 6, parts.allSatisfy({ $0.count == 2 && $0.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0)
        }) }), let first = UInt8(parts[0], radix: 16), first & 1 == 0,
              value != "00-00-00-00-00-00" else {
            throw RouterFailure(message: "请输入有效的单播 MAC 地址，例如 02:11:22:33:44:55。")
        }
        return value
    }
}

struct RouterDevice: Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let ip: String
    let mac: String
    let connection: String
    let upload: Double
    let download: Double
    var online = true
    var blocked = false
    var isCurrent = false
    var ipv6 = ""
    var ssid = ""
    var rssi = ""
    var connectedSeconds = ""
    var uploadLimit = "0"
    var downloadLimit = "0"
}

struct RouterBinding: Identifiable, Equatable, Sendable {
    let id: String
    let ip: String
    let mac: String
    let name: String
}

struct RouterBindingStatus: Equatable, Sendable {
    enum State: Equatable, Sendable { case bound, otherIP, unbound, invalidMAC }
    let records: [RouterBinding]
    let state: State
    let currentIP: String

    init(ip: String, mac: String, bindings: [RouterBinding]) {
        let requestedIP = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        currentIP = requestedIP
        guard let normalized = try? RouterAddress.mac(mac) else {
            records = []; state = .invalidMAC; return
        }
        records = bindings.filter { $0.mac == normalized }
        if records.isEmpty { state = .unbound }
        else if requestedIP.isEmpty || records.contains(where: { $0.ip == requestedIP }) { state = .bound }
        else { state = .otherIP }
    }
    var title: String {
        switch state {
        case .bound, .otherIP: "已绑定"
        case .unbound: "未绑定"
        case .invalidMAC: "待填写有效 MAC"
        }
    }
    var preferredRecord: RouterBinding? { records.first { $0.ip == currentIP } ?? records.first }
    var ips: String { records.map(\.ip).joined(separator: "、") }
}

struct RouterBindingDraft: Equatable, Sendable {
    var ip = ""
    var mac = ""
    var name = ""

    func validated(in snapshot: RouterSnapshot, replacing id: String? = nil) throws -> Self {
        var value = self
        value.ip = ip.trimmingCharacters(in: .whitespacesAndNewlines)
        value.mac = try RouterAddress.mac(mac)
        value.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let ip = RouterAddress.ipv4(value.ip), RouterAddress.isPrivate(ip),
              ip & snapshot.mask == snapshot.lanIP & snapshot.mask,
              ip != snapshot.lanIP, ip & ~snapshot.mask != 0, ip & ~snapshot.mask != ~snapshot.mask else {
            throw RouterFailure(message: "IP 必须位于路由器 LAN 网段内，且不能是网关、网络地址或广播地址。")
        }
        guard value.name.utf8.count <= 32, !value.name.contains(where: { $0.isNewline }) else {
            throw RouterFailure(message: "设备名称最多 32 个 UTF-8 字节，且不能包含换行。")
        }
        guard !snapshot.bindings.contains(where: { $0.id != id && ($0.ip == value.ip || $0.mac == value.mac) }) else {
            throw RouterFailure(message: "该 IP 或 MAC 已有绑定，请编辑现有记录。")
        }
        guard !snapshot.devices.contains(where: { $0.online && $0.ip == value.ip && $0.mac != value.mac }) else {
            throw RouterFailure(message: "该 IP 正由另一台在线设备使用，请选择其他地址。")
        }
        return value
    }
}

struct RouterSnapshot: Equatable, Sendable {
    let devices: [RouterDevice]
    let bindings: [RouterBinding]
    let lanIP: UInt32
    let mask: UInt32
    let mode: Int
    var routerMode: Bool { mode == 0 }
    var onlineDevices: [RouterDevice] { devices.filter { $0.online && !$0.blocked } }
    var offlineDevices: [RouterDevice] { devices.filter { !$0.online && !$0.blocked } }
    var blockedDevices: [RouterDevice] { devices.filter(\.blocked) }
    var nextBindingName: String {
        var index = 1
        let names = Set(bindings.map(\.id))
        while names.contains("user_bind_\(index)") { index += 1 }
        return "user_bind_\(index)"
    }

    init(_ object: [String: Any]) throws {
        guard let network = object["network"] as? [String: Any], let lan = network["lan"] as? [String: Any],
              let ip = RouterAddress.ipv4(Self.text(lan["ipaddr"])),
              let mask = RouterAddress.ipv4(Self.text(lan["netmask"])),
              mask != 0, ~mask >= 3, (~mask & (~mask &+ 1)) == 0 else { throw RouterFailure(message: "路由器未返回有效的 LAN 地址与子网掩码。") }
        self.lanIP = ip; self.mask = mask
        guard let system = object["system"] as? [String: Any], let state = system["sys_mode"] as? [String: Any],
              let mode = Int(Self.text(state["mode"])), (0...2).contains(mode) else { throw RouterFailure(message: "路由器未返回可识别的工作模式。") }
        self.mode = mode
        var merged: [String: RouterDevice] = [:]
        for table in ["offline_host", "online_host", "blocked_host"] {
          for (_, row) in try Self.rows(object, module: "hosts_info", table: table) {
            let mac = try RouterAddress.mac(Self.text(row["mac"]))
            let type = Self.text(row["type"]), band = Self.text(row["wifi_mode"])
            let link = type == "0" ? "有线" : type == "2" ? "访客 Wi-Fi" : band == "0" ? "2.4 GHz" : band == "1" ? "5 GHz" : "Wi-Fi"
            var device = RouterDevice(id: mac, name: Self.name(row["hostname"], fallback: mac), ip: Self.text(row["ip"]), mac: mac,
                                connection: link, upload: Double(Self.text(row["up_speed"])) ?? 0,
                                download: Double(Self.text(row["down_speed"])) ?? 0)
            device.online = table == "online_host" || merged[mac]?.online == true
            device.blocked = table == "blocked_host" || ["1", "true"].contains(Self.text(row["blocked"]))
            device.isCurrent = ["1", "true"].contains(Self.text(row["is_cur_host"]))
            device.ipv6 = Self.text(row["ipv6"]); device.ssid = Self.name(row["ssid"], fallback: "")
            device.rssi = Self.text(row["rssi"]); device.connectedSeconds = Self.text(row["connect_time"])
            device.uploadLimit = Self.text(row["up_limit"]); device.downloadLimit = Self.text(row["down_limit"])
            merged[mac] = device
          }
        }
        devices = merged.values.sorted {
            if $0.isCurrent != $1.isCurrent { return $0.isCurrent }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        bindings = try Self.rows(object, module: "ip_mac_bind", table: "user_bind").map { id, row in
            guard Self.validSection(id), RouterAddress.ipv4(Self.text(row["ip"])) != nil else { throw RouterFailure(message: "路由器绑定表包含无效条目。") }
            return RouterBinding(id: id, ip: Self.text(row["ip"]), mac: try RouterAddress.mac(Self.text(row["mac"])),
                                 name: Self.name(row["hostname"], fallback: ""))
        }.sorted { $0.ip.localizedStandardCompare($1.ip) == .orderedAscending }
        guard Set(devices.map(\.id)).count == devices.count, Set(bindings.map(\.id)).count == bindings.count else {
            throw RouterFailure(message: "路由器返回的设备或绑定条目有重复编号。")
        }
    }

    static func validSection(_ id: String) -> Bool {
        id.hasPrefix("user_bind_") && !id.dropFirst(10).isEmpty && id.dropFirst(10).utf8.allSatisfy({ (48...57).contains($0) })
    }
    private static func text(_ value: Any?) -> String {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return ""
    }
    private static func name(_ value: Any?, fallback: String) -> String {
        let raw = text(value), decoded = raw.removingPercentEncoding ?? raw
        return decoded.isEmpty ? fallback : decoded
    }
    private static func rows(_ object: [String: Any], module: String, table: String) throws -> [(String, [String: Any])] {
        guard let module = object[module] as? [String: Any], let rows = module[table] as? [[String: Any]] else {
            throw RouterFailure(message: "路由器未返回 \(module)/\(table) 列表。")
        }
        return try rows.map { row in
            guard row.count == 1, let entry = row.first, let fields = entry.value as? [String: Any] else { throw RouterFailure.incompatible }
            return (entry.key, fields)
        }
    }
}



enum RouterPassword {
    // TL-XDR5480 web UI's orgAuthPwd/securityEncode protocol, using JavaScript UTF-16 units.
    static func encode(_ password: String) -> String {
        let key = Array("RDpbLfCPsJZ7fiv".utf16), input = Array(password.utf16)
        let alphabet = Array("yLwVl0zKqws7LgKPRQ84Mdt708T1qQ3Ha7xv3H7NyU84p21BriUWBU43odz3iP4rBL3cD02KZciXTysVXiV8ngg6vL48rPJyAUw0HurW20xqxv9aYb4M9wK1Ae0wlro510qXeU07kV57fQMc8L6aLgMLwygtc0F10a0Dg70TOoouyFhdysuRMO51yY5ZlOZZLEal1h0t9YQW0Ko7oBwmCAHoic4HYbUyVeU3sfQ1xtXcPcf1aT303wAQhv66qzW")
        return String((0..<max(key.count, input.count)).map { index in
            alphabet[Int((index < key.count ? key[index] : 187) ^ (index < input.count ? input[index] : 187)) % alphabet.count]
        })
    }
}
