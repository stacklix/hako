import Foundation
import CoreFoundation

struct FinanceDataDataset {
    let title: String
    let source: String
    let fetchedAt: Date
    let dateField: String
    let rows: [ReferenceRow]
    let notice: String
}

enum FinanceDataTools {
    static let sources = LanguageModelTool(name: "list_data_sources", description: "列出当前账号本机金融数据、自选列表、历史缓存和可直接查询的数据服务。返回数据集 ID、字段、获取时间及可用接口示例；API 查询不限于这些示例或页面已展示的指标。", properties: [:], required: [])
    static let read = LanguageModelTool(name: "read_cached_data", description: "分页读取 list_data_sources 返回的数据集或本轮 API 结果 ID。支持字段选择、字段精确匹配和日期区间。本机数据包含获取时间，不能当作实时行情。",
        properties: ["dataset": ["type": "string"], "fields": ["type": "array", "items": ["type": "string"]],
            "filters": ["type": "object", "additionalProperties": ["type": "string"]], "from": ["type": "string", "description": "YYYY-MM-DD 或 YYYYMMDD"], "through": ["type": "string"],
            "offset": ["type": "integer", "minimum": 0], "limit": ["type": "integer", "minimum": 1, "maximum": 200]], required: ["dataset"])
    static let api = LanguageModelTool(name: "query_reference_api", description: "查询尚未抽象的宏观及参考数据 API，使用金融数据已有的 Tushare 接口配置。可查询页面未展示的宏观、财务及基金数据。行情应使用 query_market_prices，以遵循用户所选行情来源。只填写接口名称，不传服务商、URL 或凭据。parameters 值均为字符串，可通过 offset 分页，fields 为字段数组。接口权限及错误会如实返回。",
        properties: ["endpoint": ["type": "string"],
            "parameters": ["type": "object", "additionalProperties": ["type": "string"]], "fields": ["type": "array", "items": ["type": "string"]],
            "limit": ["type": "integer", "minimum": 1, "maximum": 200]], required: ["endpoint"])
    static let prices = LanguageModelTool(name: "query_market_prices", description: "通过应用统一行情接口查询股票或 ETF 的最新可用价格及前复权日线，底层严格使用配置中选择的长桥、Tushare 或 Twelve Data，不要求已加入自选。返回值说明是最新报价还是已公布日线。市场 CN_A、HK 或 US，A 股 exchange 使用 SH/SZ，HK 使用 HK，US 使用交易所 MIC，例如 XNAS/XNYS；自选数据已返回 exchange 与 asset_type，应原样使用。日线需 from/through（YYYY-MM-DD）。",
        properties: ["market": ["type": "string", "enum": ["CN_A", "HK", "US"]], "symbol": ["type": "string"], "exchange": ["type": "string"],
            "asset_type": ["type": "string", "enum": ["stock", "etf"]], "kind": ["type": "string", "enum": ["latest", "daily"]], "from": ["type": "string"], "through": ["type": "string"]], required: ["market", "symbol", "exchange", "kind"])
    static let analyze = LanguageModelTool(name: "analyze_query_result", description: "对一个数据集的全部已接收行进行精确计算，支持 count/sum/average/min/max，可按字段分组。可使用与 read_cached_data 相同的过滤和日期区间。API 结果只覆盖该次接口返回的数据，不代表数据源全量。缺失值不会当作 0。",
        properties: ["dataset": ["type": "string"], "operation": ["type": "string", "enum": ["count", "sum", "average", "min", "max"]],
            "field": ["type": "string"], "group_by": ["type": "string"], "filters": ["type": "object", "additionalProperties": ["type": "string"]],
            "from": ["type": "string"], "through": ["type": "string"]], required: ["dataset", "operation"])
    @MainActor static func skills() -> AssistantQuerySkills {
        AssistantQuerySkills([
            .init("market", "股票、ETF 最新价和历史日线",
                  "使用 query_market_prices 查询，标的不必加入自选。明确交易所、币种和数据日期，区分实时报价与最新日线。", tools: [prices.name]),
            .init("macro", "GDP、CPI、PMI 等宏观和参考指标",
                  "用 query_reference_api 查应用已配置的参考数据源。区分统计期、发布日期、同比与环比。最新一期以返回的实际期间为准。", tools: [api.name]),
            .init("financials", "公司财报、基金及其他参考数据",
                  "用 query_reference_api 查询。核对标的代码、报告期、公告日、单位和报表口径。所需参数不明确时集中询问。", tools: [api.name]),
            .init("analysis", "数据集计算、分组和比较",
                  "用 analyze_query_result 对已接收的数据集计算。说明范围、缺失值和分页限制，样本不能代表全市场。数据集失效时按原条件重查。", tools: [analyze.name]),
            .init("charts", "趋势与对比图表",
                  "使用安全 HTML 表格按时间或分组展示对比。列明单位、日期和来源，手机上少列分表。无脚本和图形绘制能力，不伪造图形。", requires: ["analysis"])
        ], tools: all, common: [sources.name, read.name])
    }

    static var all: [LanguageModelTool] { [sources, read, api, prices, analyze] }

    static func integer(_ args: [String: Any], _ key: String, default fallback: Int, range: ClosedRange<Int>) throws -> Int {
        guard let value = args[key] else { return fallback }
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue.isFinite,
              number.doubleValue.rounded() == number.doubleValue, range.contains(number.intValue) else { throw FinanceDataError("\(key) 须在 \(range.lowerBound)…\(range.upperBound) 之间。") }
        return number.intValue
    }
    static func json(_ value: Any) throws -> String { String(decoding: try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self) }
    static func objects(_ rows: [ReferenceRow]) throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(rows))
    }
    static func filtered(_ dataset: FinanceDataDataset, args: [String: Any]) throws -> [ReferenceRow] {
        guard args["filters"] == nil || args["filters"] is [String: String] else { throw FinanceDataError("filters 须为字段与文本值的对象。") }
        let filters = args["filters"] as? [String: String] ?? [:]
        func bound(_ name: String) throws -> String? {
            guard let value = args[name] else { return nil }
            guard let text = value as? String, text.range(of: #"^(\d{8}|\d{4}-\d{2}-\d{2})$"#, options: .regularExpression) != nil,
                  FinanceDataDate.valid(text) else { throw FinanceDataError("\(name) 须为有效的 YYYY-MM-DD 或 YYYYMMDD 日期。") }
            return text.replacingOccurrences(of: "-", with: "")
        }
        let from = try bound("from"), through = try bound("through")
        guard from == nil || through == nil || from! <= through! else { throw FinanceDataError("开始日期不能晚于结束日期。") }
        if from != nil || through != nil, dataset.dateField.isEmpty { throw FinanceDataError("此数据集没有统一日期字段，请按字段筛选。") }
        return dataset.rows.filter { row in
            guard filters.allSatisfy({ row[$0.key]?.text == $0.value }) else { return false }
            if from == nil && through == nil { return true }
            guard let raw = row[dataset.dateField]?.text else { return false }
            let day = String(raw.replacingOccurrences(of: "-", with: "").prefix(8))
            let period = day.split(separator: ".").first.map(String.init) ?? day
            guard [4, 6, 8].contains(period.count), period.allSatisfy(\.isNumber) else { return false }
            return (from == nil || period >= String(from!.prefix(period.count))) && (through == nil || period <= String(through!.prefix(period.count)))
        }
    }
    static func page(_ dataset: FinanceDataDataset, id: String, args: [String: Any]) throws -> String {
        let rows = try filtered(dataset, args: args)
        let offset = try integer(args, "offset", default: 0, range: 0...10_000_000)
        let limit = try integer(args, "limit", default: 100, range: 1...200)
        guard args["fields"] == nil || args["fields"] is [String] else { throw FinanceDataError("fields 须为字段数组。") }
        let fields = args["fields"] as? [String] ?? []
        var page = Array(rows.dropFirst(offset).prefix(limit)).map { row in
            FinanceDataPrivacy.row(fields.isEmpty ? row : row.filter { fields.contains($0.key) })
        }
        while try JSONEncoder().encode(page).count > 96_000, !page.isEmpty { page.removeLast(max(1, page.count / 2)) }
        return try json(["dataset": id, "source": dataset.source, "title": dataset.title,
            "fetched_at": dataset.fetchedAt.ISO8601Format(), "date_field": dataset.dateField,
            "matching_received_rows": rows.count, "returned_rows": page.count, "offset": offset,
            "has_more_received_rows": offset + page.count < rows.count,
            "notice": page.isEmpty && offset < rows.count ? "单行数据过大，请用 fields 选择更少字段。" : dataset.notice,
            "rows": objects(page)])
    }
    static func aggregate(_ dataset: FinanceDataDataset, id: String, args: [String: Any]) throws -> String {
        guard let operation = args["operation"] as? String, ["count", "sum", "average", "min", "max"].contains(operation) else { throw FinanceDataError("未知的计算方式。") }
        let field = args["field"] as? String ?? "", group = args["group_by"] as? String
        guard operation == "count" || !field.isEmpty else { throw FinanceDataError("数值计算需要指定 field。") }
        let rows = try filtered(dataset, args: args)
        let groups = Dictionary(grouping: rows) { row in group.map { row[$0]?.text ?? "[缺失]" } ?? "全部" }
        guard groups.count <= 200 else { throw FinanceDataError("分组超过 200 个，请先缩小数据范围。") }
        var values: [[String: Any]] = []
        for (name, items) in groups.sorted(by: { $0.key < $1.key }) {
            let numbers = items.compactMap { $0[field]?.number }
            let value: Double?
            switch operation {
            case "count": value = Double(items.count)
            case "sum": value = numbers.isEmpty ? nil : numbers.reduce(0, +)
            case "average": value = numbers.isEmpty ? nil : numbers.reduce(0, +) / Double(numbers.count)
            case "min": value = numbers.min()
            default: value = numbers.max()
            }
            guard value?.isFinite != false else { throw FinanceDataError("计算结果超出数值范围。") }
            values.append(["group": name, "value": value.map { $0 as Any } ?? NSNull(), "rows": items.count,
                "numeric_rows": numbers.count, "missing_or_non_numeric_rows": operation == "count" ? 0 : items.count - numbers.count])
        }
        if rows.isEmpty, operation == "count" { values = [["group": "全部", "value": 0, "rows": 0]] }
        return try json(["dataset": id, "source": dataset.source, "fetched_at": dataset.fetchedAt.ISO8601Format(), "operation": operation,
            "field": field, "matching_received_rows": rows.count, "scope": "仅本数据集已接收的行", "notice": dataset.notice, "results": values])
    }
}

enum FinanceDataDate {
    static func valid(_ value: String) -> Bool {
        let formatter = DateFormatter(); formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0); formatter.dateFormat = value.contains("-") ? "yyyy-MM-dd" : "yyyyMMdd"; formatter.isLenient = false
        return formatter.date(from: value).map { formatter.string(from: $0) == value } ?? false
    }
}

