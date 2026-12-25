import Foundation

@MainActor final class FinanceDataQueryContext {
    private let store: InvestmentReferenceStore
    private var received: [String: FinanceDataDataset] = [:]
    init(store: InvestmentReferenceStore) { self.store = store }

    func newConversation() -> FinanceDataQueryContext { .init(store: store) }

    func execute(_ call: LanguageModelCall) async throws -> String {
        guard let args = call.arguments else { throw FinanceDataError("工具参数不是有效的 JSON 对象。") }
        switch call.name {
        case FinanceDataTools.sources.name: return try list()
        case FinanceDataTools.read.name, FinanceDataTools.analyze.name:
            guard let id = args["dataset"] as? String else { throw FinanceDataError("请先选择数据集。") }
            let data = try dataset(id)
            return call.name == FinanceDataTools.read.name ? try FinanceDataTools.page(data, id: id, args: args) : try FinanceDataTools.aggregate(data, id: id, args: args)
        case FinanceDataTools.api.name:
            guard args["provider"] == nil else { throw FinanceDataError("数据源由应用配置决定，请勿传 provider。") }
            if let endpoint = args["endpoint"] as? String,
               ["daily", "fund_daily", "hk_daily", "hk_daily_adj", "us_daily", "adj_factor", "fund_adj"].contains(endpoint) {
                throw FinanceDataError("股票和 ETF 行情请使用 query_market_prices，以遵循配置所选数据源。")
            }
            var routed = args; routed["provider"] = "tushare"
            let query = try FinanceDataAPI.Query(routed)
            let key = try HakoTokens.read("tushare.token")
            let api = FinanceDataAPI(configuration: try .load(), credential: key) { request, secret in
                try await MarketAPIRequestContext.$reason.withValue("数据助手 · " + query.endpoint) {
                    try await HTTPTransport.data(for: request, source: .investmentReference, secrets: [secret], logBody: false)
                }
            }
            let rows = try await api.fetch(query)
            let title = "Tushare Pro · " + query.endpoint
            let notice = "直接 API 查询，仅包含本次接口返回的 \(rows.count) 行。返回数量受服务权限、接口上限和查询参数影响，不保证覆盖全量。"
            let data = FinanceDataDataset(title: title, source: title, fetchedAt: .now, dateField: dateField(rows), rows: rows, notice: notice)
            return try remember(data, args: ["limit": query.limit, "fields": query.fields])
        case FinanceDataTools.prices.name:
            return try remember(try await FinanceMarketDataService().query(args), args: [:])
        default: throw FinanceDataError("此工具不可用。")
        }
    }
    private func remember(_ value: FinanceDataDataset, args: [String: Any]) throws -> String {
        if received.count >= 12, let first = received.keys.sorted().first { received.removeValue(forKey: first) }
        let id = "result-" + UUID().uuidString
        received[id] = value
        return try FinanceDataTools.page(value, id: id, args: args)
    }
    private func dateField(_ rows: [ReferenceRow]) -> String {
        ["trade_date", "datetime", "date", "end_date", "ann_date", "month", "cal_date"].first { key in rows.contains { $0[key] != nil } } ?? ""
    }
    private func dataset(_ id: String) throws -> FinanceDataDataset {
        if let value = received[id] { return value }
        if id == "watchlist" {
            return .init(title: "自选列表", source: "本机自选列表", fetchedAt: .now, dateField: "", rows: store.watch.map {
                ["name": .text($0.displayName), "symbol": .text($0.symbol), "market": .text($0.marketGroup == "A" ? "CN_A" : $0.marketGroup),
                 "exchange": .text($0.exchange), "asset_type": .text($0.isETF ? "etf" : "stock"), "currency": .text($0.currency)]
            }, notice: "当前账号已加载的自选列表，不包含实时行情。")
        }
        if id == "returns" {
            let values = store.indexReturns.merging(store.stockReturns) { current, _ in current }
            let rows: [ReferenceRow] = values.keys.sorted().flatMap { key in
                (values[key] ?? []).map { value in
                    ["dataset_id": .text(key), "period": .text(value.label), "return_percent": value.value.map(ReferenceValue.number) ?? .null,
                     "date": store.snapshots[key]?.dataDate.map(ReferenceValue.text) ?? .null,
                     "source": .text(store.snapshots[key]?.source ?? "尚未加载")]
                }
            }
            return .init(title: "区间涨跌幅", source: "本机已计算区间涨跌幅", fetchedAt: .now, dateField: "date", rows: rows,
                notice: "使用页面已计算的区间涨跌幅，以各行数据日期与来源为准。缺少基准时为 null。")
        }
        guard let snapshot = store.snapshots[id] else { throw FinanceDataError("数据集不存在或尚未加载，请先列出数据源，或直接查询 API。") }
        return .init(title: ReferenceCatalog.home.first { $0.id == id }?.title ?? id, source: snapshot.source, fetchedAt: snapshot.fetchedAt, dateField: snapshot.dateField,
            rows: snapshot.rows, notice: "本机已获取数据，须以获取时间与数据日期判断时效。" + (store.errors[id].map { " 最近更新失败：" + $0 } ?? ""))
    }
    private func list() throws -> String {
        let queries = ReferenceCatalog.home
        let datasets: [[String: Any]] = store.snapshots.keys.sorted().map { id in
            let snapshot = store.snapshots[id]!
            return ["id": id, "title": queries.first { $0.id == id }?.title ?? id, "source": snapshot.source,
                "rows": snapshot.rows.count, "fetched_at": snapshot.fetchedAt.ISO8601Format(), "date_field": snapshot.dateField,
                "fields": Set(snapshot.rows.flatMap { $0.keys }).filter { !FinanceDataPrivacy.isSecret($0) }.sorted()]
        }
        let examples: [[String: Any]] = [
            ["endpoint": "stock_basic", "description": "股票基础资料，示例参数 list_status=L"],
            ["endpoint": "income", "description": "利润表，指定 ts_code 与 period 或日期范围"],
            ["endpoint": "fina_indicator", "description": "财务指标，指定 ts_code 与 period"],
            ["endpoint": "cn_gdp", "description": "季度 GDP，指定 start_q/end_q"],
            ["endpoint": "cn_pmi", "description": "采购经理指数，指定 start_m/end_m"]]
        return try FinanceDataTools.json(["datasets": datasets, "watchlist": ["id": "watchlist", "rows": store.watch.count], "computed_returns": ["id": "returns"], "api_examples": examples,
            "market_providers": EquitySettings().providers,
            "api_scope": "行情使用 query_market_prices，自动遵循应用配置所选数据源。尚未抽象的宏观及参考数据使用 query_reference_api，沿用现有 Tushare 接口配置。是否可用取决于已有权限，无需页面已接入或标的已加入自选。", "source": "金融数据与已配置金融 API"])
    }
}
