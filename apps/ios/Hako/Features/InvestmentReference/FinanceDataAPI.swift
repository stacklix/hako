import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Uses the configured service roots and credentials. No model-supplied URL or headers are accepted.
struct FinanceDataAPI {
    typealias Transport = ReferenceProvider.Transport
    let configuration: ReferenceConfiguration
    let credential: String
    let send: Transport

    struct Query: Equatable {
        let provider: String
        let endpoint: String
        let parameters: [String: String]
        let fields: [String]
        let limit: Int

        init(_ args: [String: Any]) throws {
            guard let provider = args["provider"] as? String, ["tushare", "twelve"].contains(provider),
                  let endpoint = args["endpoint"] as? String,
                  endpoint.range(of: #"^[A-Za-z][A-Za-z0-9_]{0,79}$"#, options: .regularExpression) != nil else { throw FinanceDataError("请提供数据源和有效的接口名称，不填写 URL。") }
            self.provider = provider; self.endpoint = endpoint
            let raw = args["parameters"] as? [String: Any] ?? [:]
            if args["parameters"] != nil && !(args["parameters"] is [String: Any]) { throw FinanceDataError("parameters 必须为参数对象。") }
            guard raw.count <= 30 else { throw FinanceDataError("单次查询参数过多。") }
            var parameters: [String: String] = [:]
            for (key, value) in raw {
                guard !FinanceDataPrivacy.isSecret(key), key.range(of: #"^[A-Za-z][A-Za-z0-9_]{0,63}$"#, options: .regularExpression) != nil,
                      let text = value as? String, text.count <= 2000 else { throw FinanceDataError("接口参数须为字符串，认证信息由应用注入。") }
                parameters[key] = text
            }
            let fields = args["fields"] as? [String] ?? []
            guard args["fields"] == nil || args["fields"] is [String], fields.count <= 80,
                  fields.allSatisfy({ $0.range(of: #"^[A-Za-z][A-Za-z0-9_]{0,79}$"#, options: .regularExpression) != nil && !FinanceDataPrivacy.isSecret($0) }) else { throw FinanceDataError("fields 必须为有效的字段名称数组。") }
            self.fields = fields
            limit = try FinanceDataTools.integer(args, "limit", default: 100, range: 1...200)
            if provider == "tushare" { parameters["limit"] = String(limit) }
            if provider == "twelve", endpoint == "time_series" { parameters["outputsize"] = String(limit) }
            self.parameters = parameters
        }
    }

    func fetch(_ query: Query) async throws -> [ReferenceRow] {
        guard !credential.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw FinanceDataError("请先在金融 API Token 中配置该数据源的凭据。") }
        var request: URLRequest
        if query.provider == "tushare" {
            request = URLRequest(url: configuration.tushare, timeoutInterval: 25)
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["api_name": query.endpoint, "token": credential,
                "params": query.parameters, "fields": query.fields.joined(separator: ",")])
        } else {
            guard var url = URLComponents(url: configuration.twelve.appendingPathComponent(query.endpoint), resolvingAgainstBaseURL: false) else { throw ReferenceFailure.configuration }
            url.queryItems = query.parameters.merging(["apikey": credential, "format": "JSON"]) { _, new in new }
                .sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            guard let endpoint = url.url else { throw ReferenceFailure.configuration }
            request = URLRequest(url: endpoint, timeoutInterval: 25)
        }
        do {
            let (data, response) = try await send(request, credential)
            try Task.checkCancellation()
            guard let status = response as? HTTPURLResponse else { throw FinanceDataError("数据服务未返回有效 HTTP 响应。") }
            guard data.count <= 8 << 20 else { throw FinanceDataError("接口返回过大，请缩小日期范围或选择字段。") }
            guard status.statusCode == 200 else { throw FinanceDataError("数据服务返回 HTTP \(status.statusCode)，请核对权限或稍后重试。") }
            let body = try JSONDecoder().decode(ReferenceValue.self, from: data)
            return try Self.rows(body, query: query).map { FinanceDataPrivacy.row($0, secrets: [credential]) }
        } catch is CancellationError { throw CancellationError() }
        catch { throw FinanceDataError(FinanceDataPrivacy.text(error.localizedDescription, secrets: [credential])) }
    }

    static func rows(_ value: ReferenceValue, query: Query) throws -> [ReferenceRow] {
        guard let body = value.object else { throw FinanceDataError("数据服务返回格式无效。") }
        if query.provider == "tushare" {
            guard body["code"]?.number == 0 else { throw FinanceDataError("Tushare 查询失败：" + (body["msg"]?.text ?? "请检查接口权限和参数。")) }
            guard let data = body["data"]?.object, let columns = data["fields"]?.array, let items = data["items"]?.array else { throw FinanceDataError("Tushare 未返回字段和数据行。") }
            let fields = columns.compactMap(\.text)
            guard fields.count == columns.count, Set(fields).count == fields.count else { throw FinanceDataError("Tushare 字段列表无效。") }
            return try items.map { item in
                guard let cells = item.array, cells.count == fields.count else { throw FinanceDataError("Tushare 数据列数不匹配。") }
                return Dictionary(uniqueKeysWithValues: zip(fields, cells))
            }
        }
        if body["status"]?.text == "error" { throw FinanceDataError("Twelve Data 查询失败：" + (body["message"]?.text ?? "请检查接口权限和参数。")) }
        if let values = body["values"]?.array ?? body["data"]?.array {
            return try values.map { value in
                guard let row = value.object else { throw FinanceDataError("Twelve Data 数据行无效。") }
                return row
            }
        }
        return [body]
    }
}

struct FinanceDataError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum FinanceDataPrivacy {
    static func isSecret(_ key: String) -> Bool {
        let key = key.lowercased().filter(\.isLetter)
        return ["token", "apikey", "appkey", "appsecret", "accesstoken", "authorization", "password", "secret", "cookie", "headers"].contains(key)
    }
    static func text(_ text: String, secrets: [String]) -> String {
        secrets.filter { !$0.isEmpty }.reduce(text) { result, secret in
            let escaped = secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? secret
            return result.replacingOccurrences(of: secret, with: "[已隐藏]").replacingOccurrences(of: escaped, with: "[已隐藏]")
        }
    }
    static func row(_ row: ReferenceRow, secrets: [String] = []) -> ReferenceRow {
        row.mapValues { value($0, secrets: secrets) }.filter { !isSecret($0.key) }
    }
    static func value(_ value: ReferenceValue, secrets: [String]) -> ReferenceValue {
        switch value {
        case .text(let string): .text(text(string, secrets: secrets))
        case .object(let object): .object(row(object, secrets: secrets))
        case .array(let array): .array(array.map { Self.value($0, secrets: secrets) })
        default: value
        }
    }
    static func arguments(_ value: Any) -> Any {
        if let object = value as? [String: Any] { return object.mapValues(arguments).filter { !isSecret($0.key) } }
        if let array = value as? [Any] { return array.map(arguments) }
        return value
    }
}
