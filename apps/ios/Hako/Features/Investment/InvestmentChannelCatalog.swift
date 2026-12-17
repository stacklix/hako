import Foundation

struct InvestmentChannelEndpoint: Identifiable, Sendable {
    let name: String
    let purpose: String
    let detail: String
    var method = "GET"
    var id: String { name }
}

struct InvestmentChannelDefinition: Identifiable, Sendable {
    let provider: MarketAPIProvider
    let summary: String
    let host: String
    let coverage: String
    let policy: String
    let endpoints: [InvestmentChannelEndpoint]
    var id: MarketAPIProvider { provider }
    var title: String { provider.title }
    var credentialKey: String? {
        switch provider {
        case .longbridge: "longbridge.app-key"
        case .tushare: "tushare.token"
        case .twelveData: "twelve-data.api-key"
        default: nil
        }
    }
    var credentialName: String { provider == .longbridge ? "模拟账户凭据" : provider == .tushare ? "API Token" : "API Key" }
}

enum InvestmentChannelCatalog {
    static let all: [InvestmentChannelDefinition] = [
        .init(provider: .longbridge, summary: "A 股、港股、美股、ETF", host: LongbridgeEndpoint.mainland?.host ?? "未配置大陆入口",
              coverage: "通过长桥大陆入口读取模拟账户可用的股票和 ETF 行情。",
              policy: "本机直接请求长桥。投资账本使用实际价格，金融数据股价走势和区间涨跌幅使用前复权日线。",
              endpoints: [
                .init(name: "/v1/quote/quotes", purpose: "最新报价与凭据验证", detail: "核对证券代码及报价时间。", method: "POST"),
                .init(name: "/v1/quote/history-candlesticks", purpose: "历史日线", detail: "按交易日分段查询并区分复权口径。", method: "POST")
              ]),
        .init(provider: .tushare, summary: "A 股、境内 ETF、港股通、汇率、比较基准", host: "api.tushare.pro",
              coverage: "提供 A 股、境内 ETF、港股通行情与人民币汇率中间价，以及沪深 300、标普 500 两个指数比较基准；国内期货、期权历史行情可用于补查。",
              policy: "股票、ETF、港股通和指数接口需具备相应权限。A 股 ETF 仅使用正式收盘价，不查询实时日线。A 股及境内 ETF 正式日线在实际收盘一小时后允许查询，港股通当天日线在北京时间18:00起查询，取得确认数据后计算快照。指数基准只使用已发布日线，按所属市场的次日查询；标普 500 的美东交易日按北京时间归属。基准按区间起点归零，不含分红与汇率。",
              endpoints: [
                .init(name: "daily", purpose: "A 股历史日线", detail: "补齐股票历史收盘价，用于历史估值和日终快照。", method: "POST"),
                .init(name: "fund_daily", purpose: "境内 ETF 历史日线", detail: "获取场内 ETF 的历史收盘价；不用于场外基金净值。", method: "POST"),
                .init(name: "hk_daily", purpose: "港股通历史日线", detail: "获取港股通持仓的历史收盘价，当天数据从北京时间18:00起查询。", method: "POST"),
                .init(name: "rt_k", purpose: "A 股最新价", detail: "返回带交易时间的股票报价，用于当前持仓暂估。", method: "POST"),
                .init(name: "rt_hk_k", purpose: "港股通盘中报价", detail: "用于已确认的港股交易时段；响应不含报价日期，闭市后保留已有缓存，不将无日期报价记作新一天行情。", method: "POST"),
                .init(name: "index_daily", purpose: "沪深 300 比较基准", detail: "指数代码 000300.SH。获取沪深 300 指数日线，作为组合盈亏率曲线的比较基准；使用指数收盘点位，不使用 ETF 价格。需具备指数日线权限。", method: "POST"),
                .init(name: "index_global", purpose: "标普 500 比较基准", detail: "指数代码 SPX。获取标普 500 指数日线，按北京时间归属收盘日期；作为组合盈亏率比较基准，不含分红或汇率影响。需具备国际指数接口权限。", method: "POST"),
                .init(name: "fx_midrate", purpose: "人民币汇率中间价", detail: "获取 USD/CNY、HKD/CNY 每日中间价，折算外币资产与盈亏。", method: "POST"),
                .init(name: "fut_daily / opt_daily", purpose: "国内衍生品历史补查", detail: "补充适用期货、期权合约的历史行情。", method: "POST"),
                .init(name: "trade_cal", purpose: "密钥验证", detail: "调用交易日历接口验证 Token；通过此项不代表其他行情接口已有权限。", method: "POST")
              ]),
        .init(provider: .twelveData, summary: "美股、美股 ETF、Binance Stock 报价", host: "api.twelvedata.com",
              coverage: "提供美股和美股 ETF 的搜索、最新报价及历史日线。Binance Stock 持仓的股票报价也使用此渠道。",
              policy: "美股及 ETF 正式日线在交易日实际收盘一小时后允许查询，按交易日历处理休市、半日市和夏令时；最新价仅在开市时查询，收盘后不因缺少正式日线反复补查最新价。",
              endpoints: [
                .init(name: "/symbol_search", purpose: "标的搜索", detail: "按代码或名称查找美股、ETF，核对币种和交易所，供添加持仓时选择。", method: "GET"),
                .init(name: "/quote", purpose: "最新价与暂估", detail: "获取最新可用报价。保留响应中的交易日期，闭市后也不将它直接标记为正式日线。", method: "GET"),
                .init(name: "/time_series · interval=1day", purpose: "历史日线", detail: "获取已发布的历史收盘价，用于美股及 ETF 的历史趋势和日终快照。指数比较基准由 Tushare Pro 提供。", method: "GET"),
                .init(name: "/api_usage", purpose: "密钥验证与额度", detail: "验证 API Key，并读取当前用量与套餐额度。", method: "GET")
              ]),
        .init(provider: .eastmoney, summary: "标的搜索、元数据、国内衍生品行情", host: "searchapi.eastmoney.com 等",
              coverage: "用于境内及港股通标的搜索、核对标的元数据，以及适用国内期货、期权的历史行情。比较基准已统一由 Tushare Pro 提供。",
              policy: "公开接口也可能出现网络、限流或响应格式错误。股票和 ETF 的行情按提供商设置获取。",
              endpoints: [
                .init(name: "/api/suggest/get", purpose: "标的搜索", detail: "通过 searchapi.eastmoney.com 搜索股票、ETF、基金和衍生品，取得候选代码及市场信息。", method: "GET"),
                .init(name: "/api/qt/stock/get", purpose: "元数据核对", detail: "通过 push2.eastmoney.com 核对代码、市场和报价标识，避免将同名或跨市场标的混淆。", method: "GET"),
                .init(name: "/api/qt/stock/kline/get", purpose: "历史 K 线", detail: "通过 push2his.eastmoney.com 查询适用国内期货、期权的历史行情；不再承担指数比较基准查询。", method: "GET")
              ]),
        .init(provider: .tiantianFund, summary: "场外基金已公布的历史单位净值", host: "api.fund.eastmoney.com",
              coverage: "获取场外基金已公布的历史单位净值；使用东方财富旗下的基金数据接口。",
              policy: "场外基金在15:00收盘六小时后（北京时间21:00）允许查询当天净值；只保存真实公布的净值日期，不将旧净值改成当天。货币基金的每万份收益不当作单位净值；QDII 等基金可能延迟公布。",
              endpoints: [
                .init(name: "/f10/lsjz", purpose: "公布净值与历史补数", detail: "使用基金代码和日期区间分页查询历史单位净值。最新净值只读取必要页；补齐历史时继续分页。", method: "GET")
              ]),
        .init(provider: .binance, summary: "加密现货目录、最新价、历史 K 线", host: "data-api.binance.vision / www.binance.com",
              coverage: "提供支持交易对的公开现货报价与历史 K 线，USDT 按 1:1 USD 折算。此处是行情渠道，不是交易所账户鉴权。",
              policy: "历史日价按北京时间划分。当前价格用于今日暂估，未收完的 K 线不作为历史日终收盘价。",
              endpoints: [
                .init(name: "/api/v3/exchangeInfo", purpose: "交易对目录", detail: "从 data-api.binance.vision 取得当前可交易的现货交易对，核对支持的币种。", method: "GET"),
                .init(name: "/bapi/asset/v2/public/asset/asset/get-all-asset", purpose: "币种名称", detail: "从 www.binance.com 获取公开币种名称，辅助搜索和展示。", method: "GET"),
                .init(name: "/api/v3/ticker/price", purpose: "最新现货价格", detail: "从 data-api.binance.vision 查询 USDT 交易对最新价，用于当前资产估值。", method: "GET"),
                .init(name: "/api/v3/klines", purpose: "历史日价", detail: "从 data-api.binance.vision 获取已完成 K 线，按北京时间日界线计算历史收盘价。", method: "GET")
              ])
    ]
}
