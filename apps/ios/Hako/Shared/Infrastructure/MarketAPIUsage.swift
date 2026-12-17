import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

enum LongbridgeEndpoint {
    static let mainland: URL? = {
        struct Configuration: Decodable { let longbridgeCN: URL }
        guard let file = Bundle.main.url(forResource: "InvestmentReferenceEndpoints", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let url = try? JSONDecoder().decode(Configuration.self, from: data).longbridgeCN,
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              url.path.isEmpty || url.path == "/", url.query == nil, url.fragment == nil else { return nil }
        return url
    }()
}

enum MarketAPIRequestContext {
    @TaskLocal static var reason: String?
}

// Transport channels coordinate requests independently of the usage settings catalogue.
enum MarketAPIChannel: String, Sendable {
    case longbridge, twelveData, tushare, eastmoney, binance, coinbase, ecb

    static func matching(_ host: String?) -> Self? {
        guard let host = host?.lowercased() else { return nil }
        if host == LongbridgeEndpoint.mainland?.host?.lowercased() { return .longbridge }
        if host == "api.twelvedata.com" { return .twelveData }
        if host == "api.tushare.pro" { return .tushare }
        if host == "eastmoney.com" || host.hasSuffix(".eastmoney.com") { return .eastmoney }
        if host == "binance.com" || host.hasSuffix(".binance.com") || host == "binance.vision" || host.hasSuffix(".binance.vision") { return .binance }
        if host == "coinbase.com" || host.hasSuffix(".coinbase.com") { return .coinbase }
        if host == "data-api.ecb.europa.eu" { return .ecb }
        return nil
    }
}

// Concurrency is shared per channel; credits/cooldowns remain isolated per credential.
actor MarketAPIRequestGate {
    static let shared = MarketAPIRequestGate()
    typealias Response = (Data, URLResponse)
    private struct Scope: Hashable { let channel: MarketAPIChannel; let credential: String; let operation: String }
    private struct RequestKey: Hashable {
        let request: URLRequest
        // Foundation request equality omits the HTTP body and headers.
        // Tushare sends API, symbol, date range and credentials in the body.
        let body: Data?
        let headers: [String: String]
        let session: ObjectIdentifier
    }
    private final class Flight {
        let id = UUID()
        var task: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<Response, Error>] = [:]
    }
    private struct Tail { let id: UUID; let task: Task<Void, Never> }
    private struct Budget {
        var starts: [Date] = []
        var blockedUntil = Date.distantPast
        var limit: Int
    }
    private var flights: [RequestKey: Flight] = [:]
    private var tails: [MarketAPIChannel: [Tail]] = [:]
    private var budgets: [Scope: Budget] = [:]
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (TimeInterval) async throws -> Void
    private let cooldown: TimeInterval
    private let window: TimeInterval
    private let defaultLimit: Int
    private let maximumConcurrentRequests: Int

    init(cooldown: TimeInterval = 60, window: TimeInterval = 60, defaultLimit: Int = 8,
         maximumConcurrentRequests: Int = 3,
         now: @escaping @Sendable () -> Date = { .now },
         sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { try await Task.sleep(for: .seconds($0)) }) {
        self.cooldown = cooldown; self.window = window; self.defaultLimit = defaultLimit
        precondition(maximumConcurrentRequests > 0)
        self.maximumConcurrentRequests = maximumConcurrentRequests
        self.now = now; self.sleep = sleep
    }

    func data(for request: URLRequest, session: URLSession,
              send: @escaping @Sendable () async throws -> Response) async throws -> Response {
        guard let channel = MarketAPIChannel.matching(request.url?.host) else { return try await send() }
        let key = RequestKey(request: request, body: request.httpBody,
                             headers: request.allHTTPHeaderFields ?? [:], session: ObjectIdentifier(session))
        let waiter = UUID()
        let response = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                if let flight = flights[key] {
                    flight.waiters[waiter] = continuation
                    return
                }
                let scope = Scope(channel: channel, credential: Self.credential(request), operation: Self.operation(request))
                let flight = Flight()
                flight.waiters[waiter] = continuation
                flights[key] = flight
                var lanes = tails[channel] ?? []
                let previous = lanes.count >= maximumConcurrentRequests ? lanes.removeFirst().task : nil
                let token = flight.id
                let task = Task {
                    // Even a cancelled job keeps the chain intact until its predecessor finishes.
                    if let previous { await previous.value }
                    do {
                        try Task.checkCancellation()
                        try await self.reserve(scope)
                        let result = try await send()
                        self.observe(result, request: request, scope: scope)
                        self.complete(key, token: token, result: .success(result))
                    } catch {
                        self.complete(key, token: token, result: .failure(error))
                    }
                    self.tails[channel]?.removeAll { $0.id == token }
                    if self.tails[channel]?.isEmpty == true { self.tails.removeValue(forKey: channel) }
                }
                flight.task = task
                lanes.append(Tail(id: token, task: task))
                tails[channel] = lanes
            }
        } onCancel: {
            Task { await self.cancel(key, waiter: waiter) }
        }
        // A response can be resumed just before the actor handles cancellation.
        // Never deliver that response to a caller which has already cancelled.
        try Task.checkCancellation()
        return response
    }

    private static func operation(_ request: URLRequest) -> String {
        guard MarketAPIChannel.matching(request.url?.host) == .tushare, let data = request.httpBody,
              let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              body["api_name"] as? String == "hk_daily" else { return "" }
        return "hk_daily"
    }

    private func initialLimit(_ scope: Scope) -> Int {
        scope.operation == "hk_daily" ? 1 : (scope.channel == .twelveData ? defaultLimit : Int.max)
    }

    private static func credential(_ request: URLRequest) -> String {
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        if let key = query.first(where: { ["apikey", "token"].contains($0.name.lowercased()) })?.value { return key }
        if let data = request.httpBody, let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let token = body["token"] as? String { return token }
        let authorization = request.value(forHTTPHeaderField: "Authorization") ?? ""
        let parts = authorization.split(maxSplits: 1, whereSeparator: \.isWhitespace)
        if parts.count == 2, ["apikey", "bearer"].contains(parts[0].lowercased()) { return String(parts[1]) }
        return authorization
    }

    private func reserve(_ scope: Scope) async throws {
        while true {
            try Task.checkCancellation()
            let date = now()
            var budget = budgets[scope] ?? Budget(limit: initialLimit(scope))
            let period = scope.operation == "hk_daily" ? max(window, 61) : window
            budget.starts.removeAll { date.timeIntervalSince($0) >= period }
            var until = budget.blockedUntil
            if budget.starts.count >= budget.limit, let first = budget.starts.first { until = max(until, first.addingTimeInterval(period)) }
            if until <= date {
                budget.starts.append(date)
                budgets[scope] = budget
                return
            }
            budgets[scope] = budget
            try await sleep(until.timeIntervalSince(date))
        }
    }

    private func observe(_ result: Response, request: URLRequest, scope: Scope) {
        let http = result.1 as? HTTPURLResponse
        let object = (try? JSONSerialization.jsonObject(with: result.0)) as? [String: Any]
        let code = (object?["code"] as? NSNumber)?.intValue
        let limited = http?.statusCode == 429 || code == 429 || (scope.operation == "hk_daily" && code == 40203)
        var budget = budgets[scope] ?? Budget(limit: initialLimit(scope))
        if limited { budget.blockedUntil = max(budget.blockedUntil, now().addingTimeInterval(cooldown)) }
        if scope.channel == .twelveData {
            if let used = http?.value(forHTTPHeaderField: "api-credits-used").flatMap(Int.init),
               let left = http?.value(forHTTPHeaderField: "api-credits-left").flatMap(Int.init), used >= 0, left >= 0, used + left > 0 {
                budget.limit = used + left
                if left == 0 && !limited { budget.blockedUntil = max(budget.blockedUntil, now().addingTimeInterval(window)) }
            }
            if request.url?.path == "/api_usage", let limit = (object?["plan_limit"] as? NSNumber)?.intValue, limit > 0 {
                budget.limit = limit
            }
        }
        budgets[scope] = budget
    }

    private func complete(_ key: RequestKey, token: UUID, result: Result<Response, Error>) {
        guard let flight = flights[key], flight.id == token else { return }
        flights.removeValue(forKey: key)
        for continuation in flight.waiters.values { continuation.resume(with: result) }
    }

    private func cancel(_ key: RequestKey, waiter: UUID) {
        guard let flight = flights[key], let continuation = flight.waiters.removeValue(forKey: waiter) else { return }
        continuation.resume(throwing: CancellationError())
        if flight.waiters.isEmpty { flight.task?.cancel(); flights.removeValue(forKey: key) }
    }
}

enum MarketAPIProvider: String, Codable, CaseIterable, Sendable {
    case longbridge, tushare, twelveData, eastmoney, tiantianFund, binance

    var title: String {
        switch self {
        case .longbridge: "长桥"
        case .tushare: "Tushare Pro"
        case .twelveData: "Twelve Data"
        case .eastmoney: "东方财富"
        case .tiantianFund: "天天基金"
        case .binance: "Binance"
        }
    }

    static func matching(_ host: String?) -> Self? {
        guard let host = host?.lowercased() else { return nil }
        if host == LongbridgeEndpoint.mainland?.host?.lowercased() { return .longbridge }
        if host == "api.tushare.pro" { return .tushare }
        if host == "api.twelvedata.com" { return .twelveData }
        if host == "api.fund.eastmoney.com" { return .tiantianFund }
        if host == "eastmoney.com" || host.hasSuffix(".eastmoney.com") { return .eastmoney }
        if host == "data-api.binance.vision" || host == "www.binance.com" { return .binance }
        return nil
    }
}

struct MarketAPIHourUsage: Identifiable, Equatable, Sendable {
    let hour: Date
    let succeeded: Int
    let failed: Int
    var count: Int { succeeded + failed }
    var id: Date { hour }
}

struct MarketAPIUsageSnapshot: Equatable, Sendable {
    let hours: [MarketAPIHourUsage]
    let failures: [MarketAPIFailure]
    let persistenceFailed: Bool
    var total: Int { hours.reduce(0) { $0 + $1.count } }
    var succeeded: Int { hours.reduce(0) { $0 + $1.succeeded } }
    var failed: Int { hours.reduce(0) { $0 + $1.failed } }
}

struct MarketAPIFailure: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    let provider: MarketAPIProvider
    let time: Date
    let endpoint: String
    let httpStatus: Int?
    let code: String?
    let message: String
    var symbol: String? = nil
    var exchange: String? = nil
    var queryRange: String? = nil
    var reason: String? = nil
    var responseBody: String? = nil

    var title: String {
        if httpStatus == 429 || code == "429" { return "请求频率超限" }
        if httpStatus == 401 || httpStatus == 403 { return "接口访问被拒绝" }
        if code == "NSURLErrorDomain -1001" { return "网络连接超时" }
        if httpStatus == nil { return "网络请求失败" }
        return String(message.split(whereSeparator: \.isNewline).first.map(String.init)?.prefix(80) ?? "接口请求失败")
    }

    var diagnosticText: String {
        return "\(provider.title)\n请求时间：\(time.formatted(.iso8601))\n接口：\(endpoint)\nHTTP 状态："
            + (httpStatus.map(String.init) ?? "未收到响应")
            + (code.map { "\n错误码：" + $0 } ?? "") + "\n错误信息：\n" + message
            + (symbol.map { "\n请求标的：" + $0 } ?? "")
            + (exchange.map { "\n交易所：" + $0 } ?? "")
            + (queryRange.map { "\n查询区间：" + $0 } ?? "")
            + (reason.map { "\n触发原因：" + $0 } ?? "")
            + (responseBody.map { "\n响应正文：\n" + $0 } ?? "")
    }
}

struct MarketAPIFailureDetail: Sendable {
    let httpStatus: Int?
    let code: String?
    let message: String
    var symbol: String? = nil
    var exchange: String? = nil
    var queryRange: String? = nil
    var reason: String? = nil
    var responseBody: String? = nil
}

// Device-wide request attempts, not vendor billing credits. Never store request URLs or keys.
actor MarketAPIUsage {
    enum Outcome: String, Codable, Sendable { case succeeded, failed }
    static let shared = MarketAPIUsage()
    private struct Record: Codable {
        let provider: MarketAPIProvider
        let hour: Date
        var succeeded: Int
        var failed: Int
        var count: Int { succeeded + failed }
    }
    private let file: URL
    private var failureFile: URL { file.deletingPathExtension().appendingPathExtension("failures.json") }
    private var records: [Record]?
    private var failures: [MarketAPIFailure]?
    private var persistenceFailed = false
    private var failuresPersistenceFailed = false
    static let failureLimit = 200

    init(file: URL? = nil) {
        self.file = file ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Hako/MarketAPIUsageResults.json")
    }

    static func hour(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970 / 3600) * 3600)
    }

    private func load() throws {
        guard records == nil else { return }
        records = FileManager.default.fileExists(atPath: file.path)
            ? try JSONDecoder().decode([Record].self, from: Data(contentsOf: file)) : []
    }

    private func loadFailures() throws {
        guard failures == nil else { return }
        failures = FileManager.default.fileExists(atPath: failureFile.path)
            ? try JSONDecoder().decode([MarketAPIFailure].self, from: Data(contentsOf: failureFile)) : []
    }

    private func persistFailures(at date: Date) throws {
        let start = Self.hour(date).addingTimeInterval(-23 * 3600)
        let end = Self.hour(date).addingTimeInterval(3600)
        let recent = (failures ?? []).filter { $0.time >= start && $0.time < end }.sorted { $0.time > $1.time }
        var counts: [MarketAPIProvider: Int] = [:]
        failures = recent.filter { failure in
            counts[failure.provider, default: 0] += 1
            return counts[failure.provider, default: 0] <= Self.failureLimit
        }
        try FileManager.default.createDirectory(at: failureFile.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(failures ?? []).write(to: failureFile, options: .atomic)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var target = failureFile; try target.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: failureFile.path)
        #endif
        failuresPersistenceFailed = false
    }

    nonisolated static func failureDetail(for request: URLRequest, response: URLResponse? = nil,
                                         data: Data? = nil, error: Error? = nil, secrets: [String] = [], reason: String? = nil) -> MarketAPIFailureDetail {
        let http = response as? HTTPURLResponse
        let object = data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        var redactor = HTTPLogRedactor(request: request, secrets: secrets)
        // Discover secrets in structured error responses before rendering any echoed message.
        let responseBody = data.map { redactor.responseBody($0, contentType: http?.value(forHTTPHeaderField: "Content-Type")) }
        var code: String?
        if let number = object?["code"] as? NSNumber { code = number.stringValue }
        else if let value = object?["code"] as? String { code = value }
        else if let number = (object?["ErrCode"] ?? object?["rc"]) as? NSNumber { code = number.stringValue }
        let message: String
        if let error {
            let cause = error as NSError
            code = "\(cause.domain) \(cause.code)"
            message = cause.localizedDescription
        } else if let reason = (object?["message"] as? String) ?? (object?["msg"] as? String)
                    ?? (object?["ErrMsg"] as? String), !reason.isEmpty {
            message = reason
        } else if object == nil, let data, data.count <= HTTPLogRedactor.bodyLimit,
                  let body = String(data: data, encoding: .utf8), !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            message = "响应正文：\n" + body
        } else if let http, !(200..<300).contains(http.statusCode) {
            message = HTTPURLResponse.localizedString(forStatusCode: http.statusCode)
        } else if object == nil {
            message = "响应不是有效的 JSON 数据。"
        } else if request.url?.path == "/quote" {
            message = "报价无效：缺少有效价格，或返回的标的、币种与请求不符。"
        } else {
            message = "接口返回的数据不完整或格式不符合要求。"
        }
        let query = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems ?? []
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any]
        let params = body?["params"] as? [String: Any] ?? [:]
        func parameter(_ name: String) -> String? { query.first { $0.name == name }?.value ?? params[name] as? String }
        let symbol = parameter("symbol") ?? parameter("ts_code") ?? parameter("secid") ?? parameter("fundCode") ?? parameter("input")
        let exchange = [parameter("mic_code"), parameter("exchange")].compactMap { $0 }.joined(separator: " · ")
        let start = parameter("start_date") ?? parameter("startDate") ?? parameter("beg") ?? parameter("startTime")
        let end = parameter("end_date") ?? parameter("endDate") ?? parameter("end") ?? parameter("endTime")
        let range = start.flatMap { first in end.map { first + " 至 " + $0 } }
        let cause = reason ?? ["/symbol_search": "标的搜索", "/api_usage": "连接测试", "/quote": "最新股票报价",
            "/api/suggest/get": "标的搜索", "/api/qt/stock/get": "标的元数据核对",
            "/api/qt/stock/kline/get": "历史行情补数", "/f10/lsjz": "基金公布净值",
            "/api/v3/exchangeInfo": "加密交易对目录", "/api/v3/ticker/price": "最新现货报价",
            "/api/v3/klines": "加密历史日价", "/bapi/asset/v2/public/asset/asset/get-all-asset": "公开币种名称"][request.url?.path ?? ""]
        return MarketAPIFailureDetail(httpStatus: http?.statusCode,
            code: code.map { redactor.diagnosticText($0, limit: 128) },
            message: redactor.diagnosticText(message, limit: 1400),
            symbol: symbol.map { redactor.diagnosticText($0, limit: 160) },
            exchange: exchange.isEmpty ? nil : redactor.diagnosticText(exchange, limit: 160),
            queryRange: range.map { redactor.diagnosticText($0, limit: 160) },
            reason: cause.map { redactor.diagnosticText($0, limit: 160) },
            responseBody: responseBody.map { redactor.diagnosticText($0, limit: 4096) })
    }

    private static func endpoint(for request: URLRequest) -> String {
        if MarketAPIProvider.matching(request.url?.host) == .tushare,
           let data = request.httpBody,
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let api = object["api_name"] as? String,
           api.range(of: #"^[a-zA-Z0-9_]{1,64}$"#, options: .regularExpression) != nil { return api }
        let path = request.url?.path ?? ""
        return ["/quote", "/time_series", "/symbol_search", "/api_usage", "/api/suggest/get", "/api/qt/stock/get",
                "/api/qt/stock/kline/get", "/f10/lsjz", "/api/v3/exchangeInfo", "/api/v3/ticker/price",
                "/api/v3/klines", "/bapi/asset/v2/public/asset/asset/get-all-asset"].contains(path) ? path : "行情接口"
    }

    @discardableResult private func prune(at date: Date) -> Bool {
        let end = Self.hour(date), start = end.addingTimeInterval(-23 * 3600)
        let count = records?.count
        records?.removeAll { $0.hour < start || $0.hour > end || $0.count <= 0 }
        return records?.count != count
    }

    private func persist() throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(records ?? []).write(to: file, options: .atomic)
        var values = URLResourceValues(); values.isExcludedFromBackup = true
        var target = file; try target.setResourceValues(values)
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: file.path)
        #endif
        persistenceFailed = false
    }

    // Count completed attempts in their start hour, including provider errors sent as HTTP 200.
    nonisolated static func outcome(for request: URLRequest, response: URLResponse, data: Data) -> Outcome {
        guard let provider = MarketAPIProvider.matching(request.url?.host),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) else { return .failed }
        let object = json as? [String: Any] ?? [:]
        switch provider {
        case .tushare, .longbridge:
            return (object["code"] as? NSNumber)?.intValue == 0 && object["data"] is [String: Any] ? .succeeded : .failed
        case .twelveData:
            if (object["status"] as? String)?.lowercased() == "error" { return .failed }
            if let code = object["code"] as? NSNumber, code.intValue != 200 { return .failed }
            if request.url?.path == "/quote" {
                let close = (object["close"] as? String).flatMap(Double.init) ?? (object["close"] as? NSNumber)?.doubleValue
                let symbol = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "symbol" }?.value
                guard let close, close.isFinite, close > 0,
                      let symbol, (object["symbol"] as? String)?.uppercased() == symbol.uppercased(),
                      (object["currency"] as? String)?.uppercased() == "USD" else { return .failed }
            }
            switch request.url?.path {
            case "/time_series": guard object["values"] is [[String: Any]] else { return .failed }
            case "/symbol_search": guard object["data"] is [[String: Any]] else { return .failed }
            case "/api_usage":
                guard object["current_usage"] is NSNumber, object["plan_limit"] is NSNumber else { return .failed }
            default: break
            }
            return .succeeded
        case .eastmoney:
            if request.url?.path == "/api/suggest/get" {
                guard let table = object["QuotationCodeTable"] as? [String: Any],
                      (table["Status"] as? NSNumber)?.intValue == 0, table["Data"] is [[String: Any]] else { return .failed }
            } else {
                guard (object["rc"] as? NSNumber)?.intValue == 0, let table = object["data"] as? [String: Any] else { return .failed }
                if request.url?.path == "/api/qt/stock/kline/get", !(table["klines"] is [String]) { return .failed }
            }
            return .succeeded
        case .tiantianFund:
            guard (object["ErrCode"] as? NSNumber)?.intValue == 0,
                  let table = object["Data"] as? [String: Any], table["LSJZList"] is [[String: Any]],
                  table["FundType"] as? String != "005", !(table["SYType"] as? String ?? "").contains("万份") else { return .failed }
            return .succeeded
        case .binance:
            if let code = object["code"] as? NSNumber, code.intValue != 0 { return .failed }
            switch request.url?.path {
            case "/api/v3/klines": return json is [[Any]] ? .succeeded : .failed
            case "/api/v3/exchangeInfo": return object["symbols"] is [[String: Any]] ? .succeeded : .failed
            case "/api/v3/ticker/price":
                let requested = request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) }?.queryItems?.first { $0.name == "symbol" }?.value
                guard let requested, object["symbol"] as? String == requested,
                      let price = (object["price"] as? String).flatMap(Double.init), price.isFinite, price > 0 else { return .failed }
                return .succeeded
            case "/bapi/asset/v2/public/asset/asset/get-all-asset":
                guard object["success"] as? Bool != false,
                      object["code"] == nil || object["code"] as? String == "000000",
                      object["data"] is [[String: Any]] else { return .failed }
                return .succeeded
            default: return .failed
            }
        }
    }

    func record(_ request: URLRequest, outcome: Outcome, failure: MarketAPIFailureDetail? = nil, at date: Date = .now) {
        guard let provider = MarketAPIProvider.matching(request.url?.host) else { return }
        if outcome == .failed {
            do {
                try loadFailures()
                let detail = failure ?? Self.failureDetail(for: request)
                let redactor = HTTPLogRedactor(request: request, secrets: [])
                failures?.append(.init(id: UUID(), provider: provider, time: date,
                    endpoint: redactor.diagnosticText(Self.endpoint(for: request), limit: 128),
                    httpStatus: detail.httpStatus, code: detail.code.map { redactor.diagnosticText($0, limit: 128) },
                    message: redactor.diagnosticText(detail.message),
                    symbol: detail.symbol.map { redactor.diagnosticText($0, limit: 160) },
                    exchange: detail.exchange.map { redactor.diagnosticText($0, limit: 160) },
                    queryRange: detail.queryRange.map { redactor.diagnosticText($0, limit: 160) },
                    reason: detail.reason.map { redactor.diagnosticText($0, limit: 160) },
                    responseBody: detail.responseBody.map { redactor.diagnosticText($0, limit: 4096) }))
                try persistFailures(at: max(date, failures?.map(\.time).max() ?? date))
            } catch { failuresPersistenceFailed = true }
        }
        do {
            try load()
            let hour = Self.hour(date)
            // Older requests can finish after a newer hour has already been recorded.
            let latest = max(hour, records?.map(\.hour).max() ?? hour)
            prune(at: latest)
            guard hour >= latest.addingTimeInterval(-23 * 3600) else { try persist(); return }
            if let index = records?.firstIndex(where: { $0.provider == provider && $0.hour == hour }) {
                if outcome == .succeeded { records![index].succeeded += 1 }
                else { records![index].failed += 1 }
            } else {
                records?.append(Record(provider: provider, hour: hour,
                                       succeeded: outcome == .succeeded ? 1 : 0, failed: outcome == .failed ? 1 : 0))
            }
            try persist()
        } catch { persistenceFailed = true } // Statistics must never block the market request.
    }

    func snapshot(for provider: MarketAPIProvider, at date: Date = .now) throws -> MarketAPIUsageSnapshot {
        try load()
        if prune(at: date) || persistenceFailed {
            do { try persist() } catch { persistenceFailed = true }
        }
        let start = Self.hour(date).addingTimeInterval(-23 * 3600)
        let hours = (0..<24).map { index in
            let hour = start.addingTimeInterval(Double(index) * 3600)
            let matching = records?.filter { $0.provider == provider && $0.hour == hour } ?? []
            return MarketAPIHourUsage(hour: hour,
                succeeded: matching.reduce(0) { $0 + $1.succeeded }, failed: matching.reduce(0) { $0 + $1.failed })
        }
        do {
            try loadFailures()
            if failuresPersistenceFailed || failures?.contains(where: { $0.time < start || $0.time >= Self.hour(date).addingTimeInterval(3600) }) == true {
                try persistFailures(at: date)
            }
        } catch { failuresPersistenceFailed = true }
        return MarketAPIUsageSnapshot(hours: hours,
            failures: (failures ?? []).filter { $0.provider == provider && $0.time >= start && $0.time < Self.hour(date).addingTimeInterval(3600) },
            persistenceFailed: persistenceFailed || failuresPersistenceFailed)
    }
}
