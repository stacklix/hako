import Foundation

enum VLogsStatusCode {
    static let classes = ["1xx", "2xx", "3xx", "4xx", "5xx"]
    static let clientClosedRequest = 499
    static let clientErrors = 400..<clientClosedRequest

    static func rangeExpression(for value: String) -> String? {
        guard classes.contains(value), let first = value.first?.wholeNumberValue else { return nil }
        let range = value == "4xx" ? clientErrors : (first * 100)..<((first + 1) * 100)
        return "status:range[\(range.lowerBound),\(range.upperBound))"
    }

    static func exact(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.utf8.count == 3, value.utf8.allSatisfy({ (48...57).contains($0) }),
              let code = Int(value), (100...599).contains(code) else {
            throw VLogsFailure(message: "请输入 100–599 之间的三位状态码。")
        }
        return value
    }
}

enum VLogsFilterKey: String, Codable, CaseIterable, Identifiable, Sendable {
    case groups, statuses, levels, methods, path, duration, clientIP, remoteIP, size, bytesRead, application, logger, proto, tls, streams
    var id: String { rawValue }
    var title: String {
        switch self {
        case .groups: "服务 / 域名"; case .statuses: "状态码"; case .levels: "日志级别"; case .methods: "请求方法"
        case .path: "请求路径"; case .duration: "请求耗时"; case .clientIP: "客户端 IP"; case .remoteIP: "直连 IP"
        case .size: "响应数据量"; case .bytesRead: "请求读取量"; case .application: "应用"; case .logger: "Logger"
        case .proto: "HTTP 协议"; case .tls: "TLS 版本"; case .streams: "日志流"
        }
    }
    var field: String {
        switch self {
        case .groups: ""; case .statuses: "status"; case .levels: "level"; case .methods: "request.method"
        case .path: "request.uri"; case .duration: "duration"; case .clientIP: "request.client_ip"; case .remoteIP: "request.remote_ip"
        case .size: "size"; case .bytesRead: "bytes_read"; case .application: "application"; case .logger: "logger"
        case .proto: "request.proto"; case .tls: "request.tls.version"; case .streams: "_stream_id"
        }
    }
    var numeric: Bool { [.duration, .size, .bytesRead].contains(self) }
    var text: Bool { [.path, .clientIP, .remoteIP].contains(self) }
    var multiple: Bool { !numeric && !text }
    var unit: String { self == .duration ? "ms" : "KB" }
    var factor: Double { self == .duration ? 0.001 : 1024 }
}

enum VLogsFilterOperator: String, Codable, CaseIterable, Sendable {
    case contains, equals, prefix, notContains, empty, notEmpty, atLeast, atMost, between
    var title: String {
        switch self {
        case .contains: "包含"; case .equals: "等于"; case .prefix: "前缀"; case .notContains: "不包含"
        case .empty: "为空"; case .notEmpty: "非空"; case .atLeast: "至少 ≥"; case .atMost: "至多 ≤"; case .between: "范围"
        }
    }
    static let text: [Self] = [.contains, .equals, .prefix, .notContains, .empty, .notEmpty]
    static let number: [Self] = [.atLeast, .atMost, .between]
}

struct VLogsFilterValue: Codable, Hashable, Sendable {
    var values: [String] = []
    var operation: VLogsFilterOperator = .contains
    var text = ""
    var upper = ""
    mutating func addStatus(_ input: String) throws {
        let code = try VLogsStatusCode.exact(input)
        var next = self
        if !next.values.contains(code) { next.values.append(code) }
        try next.validate(.statuses)
        self = next
    }
    func active(_ key: VLogsFilterKey) -> Bool {
        key.multiple ? !values.isEmpty : [.empty, .notEmpty].contains(operation) || !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (operation == .between && !upper.isEmpty)
    }
    func validate(_ key: VLogsFilterKey) throws {
        guard active(key) else { return }
        guard values.count <= 100, values.allSatisfy({ $0.utf8.count <= 4096 }), text.utf8.count <= 4096 else { throw VLogsFailure(message: "筛选条件过长，请减少选项或缩短内容。") }
        if key.numeric {
            guard VLogsFilterOperator.number.contains(operation), let lower = Double(text), lower.isFinite, lower >= 0, (lower * key.factor).isFinite else { throw VLogsFailure(message: "\(key.title)须填写有效的非负数。") }
            if operation == .between {
                guard let upper = Double(upper), upper.isFinite, upper >= lower, (upper * key.factor).isFinite else { throw VLogsFailure(message: "最大值须为有效数字，且不小于最小值。") }
            }
        } else if key.text, !VLogsFilterOperator.text.contains(operation) { throw VLogsFailure(message: "文本匹配方式无效。") }
    }
    func expression(_ key: VLogsFilterKey, grouping: VLogsGrouping = VLogsGrouping()) throws -> String {
        try validate(key)
        guard active(key) else { return "*" }
        let quote = VLogsQuery.quote, field = quote(key.field)
        if key.multiple {
            let clauses = try Array(Set(values)).sorted().map { value -> String in
                if key == .groups {
                    if value.hasPrefix("domain:") { return "(" + grouping.filter(kind: .domain, value: String(value.dropFirst(7))) + ")" }
                    if value.hasPrefix("service:") { return "(" + grouping.filter(kind: .service, value: String(value.dropFirst(8))) + ")" }
                    throw VLogsFailure(message: "服务或域名筛选无效。")
                }
                if key == .statuses, let range = VLogsStatusCode.rangeExpression(for: value) { return range }
                return key == .streams ? VLogsQuery.streamExpression(value) : field + ":=" + quote(value)
            }
            return "(" + clauses.joined(separator: " OR ") + ")"
        }
        if key.numeric {
            let lower = Double(text)! * key.factor
            return operation == .between ? field + ":range[\(lower),\(Double(upper)! * key.factor)]" : field + (operation == .atMost ? ":<=" : ":>=") + String(lower)
        }
        switch operation {
        case .empty: return field + ":\"\""
        case .notEmpty: return "NOT " + field + ":\"\""
        case .equals: return field + ":=" + quote(text)
        case .prefix: return field + ":=" + quote(text) + "*"
        default:
            let pattern = quote("(?i)" + NSRegularExpression.escapedPattern(for: text))
            return (operation == .notContains ? "NOT " : "") + field + ":~" + pattern
        }
    }
    func summary(_ key: VLogsFilterKey) -> String {
        guard active(key) else { return "不限" }
        if key.multiple {
            let labels = values.map { value -> String in
                if key == .groups {
                    let label = value.hasPrefix("domain:") ? VLogsDomain.host(String(value.dropFirst(7))) : String(value.dropFirst(8))
                    return label.isEmpty ? "（未标注）" : label
                }
                return value.isEmpty ? "（空）" : key == .levels ? value.uppercased() : value
            }
            return labels.prefix(2).joined(separator: "、") + (labels.count > 2 ? " 等 \(labels.count) 项" : "")
        }
        if key.numeric { return (operation == .between ? text + "–" + upper : (operation == .atMost ? "≤ " : "≥ ") + text) + " " + key.unit }
        if [.empty, .notEmpty].contains(operation) { return operation.title }
        return operation.title + " " + text
    }
}

struct VLogsFilters: Codable, Hashable, Sendable {
    var items: [String: VLogsFilterValue] = [:]
    subscript(key: VLogsFilterKey) -> VLogsFilterValue {
        get { items[key.rawValue] ?? VLogsFilterValue(operation: key.numeric ? .atLeast : [.clientIP, .remoteIP].contains(key) ? .equals : .contains) }
        set { items[key.rawValue] = newValue }
    }
    var activeKeys: [VLogsFilterKey] { VLogsFilterKey.allCases.filter { self[$0].active($0) } }
    var normalized: Self { Self(items: items.filter { key, value in VLogsFilterKey(rawValue: key).map { value.active($0) } ?? true }) }
    func expression(grouping: VLogsGrouping = VLogsGrouping()) throws -> String {
        guard items.keys.allSatisfy({ VLogsFilterKey(rawValue: $0) != nil }) else { throw VLogsFailure(message: "筛选字段无效。") }
        return try activeKeys.map { try self[$0].expression($0, grouping: grouping) }.joined(separator: " ")
    }
}

extension VLogsQuery {
    var editableFilters: VLogsFilters {
        var value = filters ?? VLogsFilters()
        if let domain { value[.groups].values.append("domain:" + domain) }
        if let service { value[.groups].values.append("service:" + service) }
        if let status { value[.statuses].values.append(status) }
        if let level { value[.levels].values.append(level) }
        if let streamID { value[.streams].values.append(streamID) }
        if !value[.groups].values.isEmpty {
            value[.groups].values = Array(Set(value[.groups].values.map { $0.hasPrefix("domain:") ? "domain:" + VLogsDomain.host(String($0.dropFirst(7))) : $0 })).sorted()
        }
        return value
    }
    mutating func applyFilters(_ value: VLogsFilters) {
        service = nil; domain = nil; level = nil; status = nil; streamID = nil
        filters = value.normalized.activeKeys.isEmpty ? nil : value.normalized
    }
}
