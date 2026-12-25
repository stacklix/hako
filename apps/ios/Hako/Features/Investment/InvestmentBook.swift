import Foundation

enum InvestmentPrecision {
    static let unitPriceScale = 4
    enum InputRule: Equatable {
        case amount, unitPrice

        static func price(for kind: InvestmentKind?) -> Self {
            kind?.usesUnitPrice == true ? .unitPrice : .amount
        }
    }

    static func scale(for value: Decimal, exchangeRate: Bool = false, unitPrice: Bool = false) -> Int {
        if unitPrice { return unitPriceScale }
        if exchangeRate { return 4 }
        var input = value < 0 ? -value : value, twoPlaces = Decimal(), integer = Decimal()
        NSDecimalRound(&twoPlaces, &input, 2, .down)
        NSDecimalRound(&integer, &input, 0, .down)
        return integer == 0 && twoPlaces == 0 ? 4 : 2
    }

    static func rounded(_ value: Decimal, exchangeRate: Bool = false, unitPrice: Bool = false) -> Decimal {
        var input = value, result = Decimal()
        NSDecimalRound(&result, &input, scale(for: value, exchangeRate: exchangeRate, unitPrice: unitPrice), .plain)
        return result
    }

    static func string(_ value: Decimal, exchangeRate: Bool = false, unitPrice: Bool = false) -> String {
        NSDecimalNumber(decimal: rounded(value, exchangeRate: exchangeRate, unitPrice: unitPrice)).stringValue
    }

    static func inputMessage(field: String, rule: InputRule) -> String {
        if rule == .unitPrice { return field + "最多保留 \(unitPriceScale) 位小数。请修改输入，系统不会自动舍入。" }
        return field + "超出允许精度：通常最多 2 位小数，绝对值小于 0.01 时最多 4 位。请修改输入，系统不会自动舍入。"
    }

    static func validateInput(_ value: Decimal, field: String, rule: InputRule = .amount) throws {
        guard rounded(value, unitPrice: rule == .unitPrice) == value else {
            throw InvestmentError.invalid(inputMessage(field: field, rule: rule))
        }
    }

    static func parseInput(_ input: String, field: String, allowZero: Bool = false,
                           preservesPrecision: Bool = false, rule: InputRule = .amount) throws -> Decimal {
        let separator = Locale.current.decimalSeparator ?? "."
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: separator, with: ".")
        guard value.range(of: #"^(?:[0-9]+(?:\.[0-9]+)?|\.[0-9]+)$"#, options: .regularExpression) != nil,
              let decimal = exactInput(value), decimal <= 1_000_000_000_000,
              allowZero ? decimal >= 0 : decimal > 0 else {
            throw InvestmentError.invalid("请输入有效的" + field + "。")
        }
        if !preservesPrecision { try validateInput(decimal, field: field, rule: rule) }
        return decimal
    }

    static func parseCost(_ input: String) throws -> Decimal {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let negative = text.hasPrefix("-")
        return try parseInput(negative ? String(text.dropFirst()) : text, field: "成本价",
                              allowZero: true, rule: .unitPrice) * (negative ? -1 : 1)
    }

    static func exactInput(_ text: String) -> Decimal? {
        guard let value = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")), !value.isNaN else { return nil }
        let negative = text.hasPrefix("-")
        let parts = (negative ? String(text.dropFirst()) : text).split(separator: ".", omittingEmptySubsequences: false)
        let integer = String(parts[0].drop(while: { $0 == "0" }))
        let fraction = parts.count > 1 ? String(parts[1].reversed().drop(while: { $0 == "0" }).reversed()) : ""
        let unsigned = (integer.isEmpty ? "0" : integer) + (fraction.isEmpty ? "" : "." + fraction)
        let canonical = (negative && unsigned != "0" ? "-" : "") + unsigned
        // Decimal has finite significant precision. Reject inputs it cannot
        // represent exactly rather than silently truncating user-entered units.
        guard NSDecimalNumber(decimal: value).stringValue == canonical else { return nil }
        return value
    }

    static func display(_ value: Decimal, exchangeRate: Bool = false, unitPrice: Bool = false) -> String {
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.numberStyle = .decimal
        formatter.usesGroupingSeparator = false
        let roundedValue = rounded(value, exchangeRate: exchangeRate, unitPrice: unitPrice)
        let scale = scale(for: roundedValue, exchangeRate: exchangeRate, unitPrice: unitPrice)
        formatter.minimumFractionDigits = scale
        formatter.maximumFractionDigits = scale
        return formatter.string(from: NSDecimalNumber(decimal: roundedValue)) ?? string(value, exchangeRate: exchangeRate, unitPrice: unitPrice)
    }
}

enum InvestmentCurrency: String, Codable, CaseIterable, Identifiable, Sendable {
    case cny = "CNY", hkd = "HKD", usd = "USD"

    var id: Self { self }
    var title: String {
        switch self {
        case .cny: "人民币"
        case .hkd: "港币"
        case .usd: "美元"
        }
    }
}

enum InvestmentKind: String, Codable, CaseIterable, Identifiable {
    case stock = "股票", fund = "基金", etf = "ETF", option = "期权", future = "期货", insurance = "保险"
    case wealth = "理财产品", deposit = "定期存款", certificate = "大额存单", crypto = "加密货币", generic = "通用"

    var id: Self { self }
    var title: String { self == .crypto ? "现货" : rawValue }
    var unit: String {
        switch self {
        case .stock: "股"
        case .fund, .etf, .insurance: "份"
        case .option: "张"
        case .future: "手"
        case .deposit, .certificate, .generic, .wealth: "笔"
        case .crypto: "单位"
        }
    }
    var usesMargin: Bool { self == .future }
    var derivative: Bool { self == .option || usesMargin }
    var supportsPlan: Bool { self == .stock || self == .fund || self == .etf }
    var requiresCatalog: Bool { [.stock, .fund, .etf, .crypto].contains(self) }
    var supportsCashDividends: Bool { self == .stock || self == .fund || self == .etf }
    var supportsTradeFees: Bool { self != .insurance && !usesBalance }
    var isTermDeposit: Bool { self == .deposit || self == .certificate }
    var usesBalance: Bool { isTermDeposit || self == .generic || self == .wealth }
    var isManual: Bool { self == .insurance || self == .wealth || usesBalance }
    var usesUnitPrice: Bool { !isManual }
    var supportsManualQuote: Bool { self == .insurance }

    func quantityInputScale(in currency: InvestmentCurrency) -> Int? {
        if [.etf, .fund, .crypto].contains(self) || (self == .stock && currency == .usd) { return 3 }
        return [.stock, .option, .future].contains(self) ? 0 : nil
    }

    func validateTradeQuantity(_ value: Decimal, currency: InvestmentCurrency) throws {
        guard let scale = quantityInputScale(in: currency) else { return }
        var input = value, rounded = Decimal()
        NSDecimalRound(&rounded, &input, scale, .plain)
        guard rounded == value else {
            throw InvestmentError.invalid(scale == 3
                ? "数量最多支持 3 位小数。请修改输入，系统不会自动舍入。"
                : "该类型的数量必须是整数。")
        }
    }

}

enum InvestmentContractSide: String, Codable, CaseIterable, Identifiable {
    case long = "多仓", short = "空仓"

    var id: Self { self }
    var shortCode: String { self == .short ? "S" : "L" }
    var shortTitle: String { self == .short ? "空" : "多" }
}

enum InvestmentStablecoin: String, Codable, CaseIterable, Identifiable {
    case usdt = "USDT", usdc = "USDC"

    var id: Self { self }

    static func isCashCode(_ code: String) -> Bool {
        let symbol = code.uppercased()
        return symbol == InvestmentCurrency.usd.rawValue || Self(rawValue: symbol) != nil
    }
}

enum InvestmentAccountType: String, Codable, CaseIterable, Identifiable {
    case securities = "证券账户", fundWealth = "基金理财账户", futures = "期货账户"
    case deposits = "存款账户", crypto = "加密货币账户", insurance = "保险账户"

    var id: Self { self }

    static func available(in currency: InvestmentCurrency) -> [Self] {
        switch currency {
        case .cny: [.securities, .fundWealth, .futures, .deposits, .insurance]
        case .usd: [.securities, .crypto]
        case .hkd: [.insurance]
        }
    }

    func kinds(in currency: InvestmentCurrency) -> [InvestmentKind] {
        guard Self.available(in: currency).contains(self) else { return [] }
        return switch self {
        case .securities: [.stock, .etf]
        case .fundWealth: [.fund, .wealth]
        case .futures: [.future]
        case .deposits: [.deposit, .certificate]
        case .crypto: [.crypto, .generic]
        case .insurance: [.insurance]
        }
    }
}

struct InvestmentDepositTerms: Codable, Hashable {
    let annualRate: Decimal
    let maturity: Date
}

extension InvestmentKind {
    var instrumentType: String {
        switch self {
        case .stock: "stock"
        case .fund: "fund"
        case .etf: "etf"
        case .option: "option"
        case .future: "future"
        case .insurance: "insurance"
        case .wealth: "wealth"
        case .deposit: "deposit"
        case .certificate: "certificate"
        case .crypto: "crypto"
        case .generic: "generic"
        }
    }
}

struct InvestmentInstrumentIdentity: Hashable {
    let id: String
    let symbol: String
    let exchange: String

    init(kind: String, symbol: String, market: String, currency: String) {
        let kind = kind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let currency = currency.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var code = symbol.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var venue = market.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        var scope = venue
        if kind == "crypto" {
            scope = "CRYPTO"
            if code.contains("/") { code = String(code.split(separator: "/", omittingEmptySubsequences: false)[0]) }
            if venue == "BINANCE", code.hasSuffix("USDT"), code.count > 4 { code = String(code.dropLast(4)) }
            venue = "BINANCE"
        } else if kind == "fund", currency == "CNY" {
            scope = "CN"; venue = "OF"
            if !code.contains(".") { code += ".OF" }
        } else if ["stock", "etf"].contains(kind), currency == "USD" {
            scope = "US"; venue = "US"
            if code.hasSuffix(".US") { code = String(code.dropLast(3)) }
        } else if ["stock", "etf"].contains(kind), currency == "HKD" {
            scope = "HK"; venue = "XHKG"
            if code.hasSuffix(".HK") { code = String(code.dropLast(3)) }
            while code.count < 5 { code = "0" + code }
            code += ".HK"
        } else if ["stock", "etf"].contains(kind), currency == "CNY" {
            scope = "CN"
            let suffix = ["SH":"SH", "XSHG":"SH", "SZ":"SZ", "XSHE":"SZ", "BJ":"BJ", "XBSE":"BJ"][venue]
            if !code.contains("."), let suffix { code += "." + suffix }
            let parts = code.split(separator: ".")
            if parts.count == 2, let mic = ["SH":"XSHG", "SZ":"XSHE", "BJ":"XBSE"][String(parts[1])] { venue = mic }
        } else {
            venue = ["SHF":"SHFE", "ZCE":"CZCE", "CFX":"CFFEX", "GFE":"GFEX", "SH":"XSHG", "SZ":"XSHE"][venue] ?? venue
            scope = venue
        }
        if scope.isEmpty { scope = "GLOBAL" }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        id = [kind.uppercased(), scope, code, currency].map { $0.addingPercentEncoding(withAllowedCharacters: allowed)! }.joined(separator: ":")
        self.symbol = code
        exchange = venue
    }
}

struct InvestmentAsset: Codable, Identifiable, Hashable {
    var catalogKey: String { [kind.rawValue, currency.rawValue, market, code].joined(separator: "|") }
    var id = UUID()
    var instrumentID: String?
    var name: String
    var code: String
    var market: String
    var kind: InvestmentKind
    var currency: InvestmentCurrency
    var multiplier: Decimal = 1
    var depositTerms: InvestmentDepositTerms?
    var contractSide: InvestmentContractSide?
    var displayName: String { name }
    var displayCode: String { code }
    var marketInstrument: InvestmentInstrumentIdentity {
        InvestmentInstrumentIdentity(kind: kind.instrumentType, symbol: code, market: market, currency: currency.rawValue)
    }

    func matches(_ other: Self) -> Bool {
        (kind == .generic ? name == other.name : code == other.code) && market == other.market && kind == other.kind && currency == other.currency
            && contractSide == other.contractSide
    }

    static let stockConnectMarket = "HK_CONNECT"
    var isStockConnect: Bool { market == Self.stockConnectMarket }
    var settlementCurrency: InvestmentCurrency { isStockConnect ? .cny : currency }
    var supportsPlan: Bool { kind.supportsPlan && !isStockConnect }
    var kindLabel: String {
        if isStockConnect { return "港股通 · " + kind.title }
        if let contractSide { return kind.title + " · " + contractSide.rawValue }
        return kind.title
    }
    var priceDirection: Decimal { kind.usesMargin && contractSide == .short ? -1 : 1 }
    func contractExposure(quantity: Decimal, price: Decimal) -> Decimal {
        quantity * multiplier * price
    }

    func transactionTitle(_ event: InvestmentEventKind) -> String {
        if kind.usesMargin {
            if event == .buy { return contractSide == .short ? "开空" : "开多" }
            if event == .sell { return contractSide == .short ? "平空" : "平多" }
        }
        if kind == .wealth {
            if event == .buy { return "申购" }
            if event == .sell { return "赎回" }
            if event == .adjustment { return "更新理财余额" }
            if event == .income { return "实收收益" }
        }
        if kind == .generic {
            if event == .buy { return "投入" }
            if event == .sell { return "取出" }
            if event == .adjustment { return "调整余额" }
        }
        if kind.isTermDeposit {
            if event == .buy { return "存入" }
            if event == .sell { return "支取" }
            if event == .adjustment { return "调整余额" }
            if event == .income { return "支取利息" }
        }
        guard kind == .insurance else { return event.rawValue }
        switch event {
        case .buy: return "缴纳保费"
        case .sell: return "退保"
        default: return event.rawValue
        }
    }

    static let mainlandMICs = ["SH": "XSHG", "SZ": "XSHE", "BJ": "XBSE"]
    private static let usEquityVenues: Set<String> = ["US", "XNAS", "XNYS", "XASE", "ARCX", "BATS",
        "BATY", "EDGA", "EDGX", "XNGS", "XNMS", "XNCM", "XOTC", "OTCM", "IEXG", "MEMX"]
    private static let usDerivativeVenues: Set<String> = ["US", "XCME", "XCBT", "XNYM", "XCEC", "XCBF", "XCBO"]

    var mainlandSymbol: (base: String, venue: String)? {
        let parts = code.uppercased().split(separator: ".", omittingEmptySubsequences: false)
        guard (1...2).contains(parts.count), !parts[0].isEmpty else { return nil }
        let base = String(parts[0])
        let suffix = parts.count == 2 ? String(parts[1]) : nil
        let market = self.market.uppercased()
        let aliases: [String: String] = kind.derivative
            ? ["SH":"SH", "SZ":"SZ", "SHF":"SHF", "DCE":"DCE", "ZCE":"ZCE", "CFX":"CFX",
               "INE":"INE", "GFE":"GFE", "XSHG":"SH", "XSHE":"SZ", "SHFE":"SHF", "CZCE":"ZCE", "CFFEX":"CFX", "GFEX":"GFE"]
            : ["SH":"SH", "SZ":"SZ", "BJ":"BJ", "OF":"OF", "XSHG":"SH", "XSHE":"SZ", "XBSE":"BJ"]
        let explicit = suffix.flatMap { aliases[$0] }
        let selected = aliases[market]
        guard suffix == nil || explicit != nil, market.isEmpty || selected != nil,
              explicit == nil || selected == nil || explicit == selected else { return nil }
        let venue = explicit ?? selected

        if kind.derivative {
            guard let venue, kind == .option || (venue != "SH" && venue != "SZ"),
                  base.range(of: #"^[A-Z0-9]+(?:-[A-Z0-9]+)*$"#, options: .regularExpression) != nil else { return nil }
            return (base, venue)
        }
        guard base.count == 6, base.utf8.allSatisfy({ (48...57).contains($0) }),
              base != "000000", !base.hasPrefix("900"), !base.hasPrefix("200") else { return nil }
        if kind == .fund {
            let fundVenue = venue ?? "OF"
            return ["OF", "SH", "SZ"].contains(fundVenue) ? (base, fundVenue) : nil
        }
        let inferred: String
        switch kind {
        case .stock:
            if ["60", "68"].contains(where: { base.hasPrefix($0) }) { inferred = "SH" }
            else if ["00", "30"].contains(where: { base.hasPrefix($0) }) { inferred = "SZ" }
            else if ["4", "8", "92"].contains(where: { base.hasPrefix($0) }) { inferred = "BJ" }
            else { return nil }
        case .etf:
            if base.hasPrefix("5") { inferred = "SH" }
            else if base.hasPrefix("15") { inferred = "SZ" }
            else { return nil }
        default: return nil
        }
        return venue == nil || venue == inferred ? (base, inferred) : nil
    }

    static func stockConnectCode(_ code: String) -> String? {
        let symbol = code.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = symbol.hasSuffix(".HK") ? String(symbol.dropLast(3)) : symbol
        guard (1...5).contains(digits.count), digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let number = Int(digits), number > 0 else { return nil }
        // The Hong Kong listings used here quote in HKD.
        let otherCounters = [9000...9599, 9700...9849, 10900...10999, 41500...41599, 80000...89999]
        guard !otherCounters.contains(where: { $0.contains(number) }) else { return nil }
        return String(format: "%05d.HK", number)
    }

    var isHongKongEquity: Bool {
        guard kind == .stock || kind == .etf else { return false }
        let symbol = code.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let venue = market.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if symbol.hasSuffix(".HK") || ["HK", "XHKG", "HKEX", "SEHK"].contains(venue) { return true }
        return venue.isEmpty && (1...5).contains(symbol.count)
            && symbol.utf8.allSatisfy { (48...57).contains($0) }
    }

    func validateEntry(in account: InvestmentAccount) throws {
        let type = account.type
        guard type.kinds(in: account.currency).contains(kind),
              !isStockConnect || account.allowsStockConnect else {
            throw InvestmentError.invalid("此账户类型不支持该资产。")
        }
        try validateMarket(settlingIn: account.currency)
        if type == .fundWealth, kind == .fund, mainlandSymbol?.venue != "OF" {
            throw InvestmentError.invalid("基金理财账户中的基金仅支持场外基金。")
        }
    }

    func validateMarket(settlingIn accountCurrency: InvestmentCurrency) throws {
        if isStockConnect {
            guard accountCurrency == .cny, currency == .hkd, kind == .stock || kind == .etf,
                  Self.stockConnectCode(code) == code else {
                throw InvestmentError.invalid("港股通仅支持在人民币账户录入港币报价的股票或 ETF，请检查标的代码。")
            }
            return
        }
        guard !isHongKongEquity else { throw InvestmentError.invalid("港股和港交所 ETF 请通过人民币账户的港股通入口录入。") }
        let mismatch = InvestmentError.invalid("此账户只允许录入以 \(accountCurrency.title)（\(accountCurrency.rawValue)）计价的资产，请检查标的代码和交易所。")
        guard currency == accountCurrency else { throw mismatch }
        let symbol = code.uppercased()
        let venue = market.uppercased()
        if kind == .crypto {
            guard accountCurrency == .usd, venue.isEmpty || venue == "BINANCE",
                  symbol.range(of: #"^[A-Z0-9]{1,20}$"#, options: .regularExpression) != nil else { throw mismatch }
            return
        }
        if kind == .generic {
            guard accountCurrency == .usd, venue.isEmpty, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw mismatch }
            return
        }
        if kind == .wealth || kind.isTermDeposit {
            guard accountCurrency == .cny, venue.isEmpty else { throw mismatch }
            return
        }
        if kind == .insurance {
            guard accountCurrency == .cny || accountCurrency == .hkd, venue.isEmpty else { throw mismatch }
            return
        }
        switch accountCurrency {
        case .cny:
            guard mainlandSymbol != nil else {
                throw InvestmentError.invalid("请输入境内标的代码，期货请带交易所后缀。")
            }
            return
        case .hkd:
            guard kind == .insurance, venue.isEmpty else { throw mismatch }
            return
        case .usd: break
        }

        let usVenues = kind.derivative ? Self.usDerivativeVenues : Self.usEquityVenues
        guard venue.isEmpty || usVenues.contains(venue) else { throw mismatch }
        let ticker = symbol.hasSuffix(".US") ? String(symbol.dropLast(3)) : symbol
        if kind.derivative {
            guard (usVenues.contains(venue) || symbol.hasSuffix(".US")), !ticker.contains("."), !ticker.isEmpty else {
                throw InvestmentError.invalid("录入美元期货或期权时，请填写美国交易所代码，例如 XCME 或 XCBO。")
            }
            return
        }
        let tickerPattern = #"^[A-Z][A-Z0-9]*(?:[.-][ABC])?$"#
        guard ticker.range(of: tickerPattern, options: .regularExpression) != nil else { throw mismatch }
    }
}

struct InvestmentQuote: Codable, Equatable, Identifiable {
    var day: Date
    var price: Decimal
    var source: String?
    var isDailyClose: Bool? = nil
    var id: Date { day }
}

struct InvestmentTradingCalendar: Codable, Equatable, Sendable {
    struct Session: Codable, Equatable, Sendable {
        var open: String
        var close: String
    }
    var market: String
    var year: Int
    var tradingDays: String
    var sessionOverrides: [String: [Session]]

    static func market(for asset: InvestmentAsset) -> String? {
        guard asset.kind == .stock || asset.kind == .etf else { return nil }
        if asset.isStockConnect || asset.isHongKongEquity { return "HK" }
        if asset.usesUSEquityClose { return "US" }
        if asset.currency == .cny, asset.mainlandSymbol != nil { return "CN_A" }
        return nil
    }

    static func formatter(market: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: market == "US" ? "America/New_York" : market == "HK" ? "Asia/Hong_Kong" : "Asia/Shanghai")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }

    func sessions(on date: String) -> [Session]? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let formatter = Self.formatter(market: market)
        formatter.timeZone = calendar.timeZone
        guard let day = formatter.date(from: date), calendar.component(.year, from: day) == year,
              let ordinal = calendar.ordinality(of: .day, in: .year, for: day),
              let expected = calendar.range(of: .day, in: .year, for: day)?.count,
              tradingDays.utf8.count == expected, tradingDays.utf8.allSatisfy({ $0 == 48 || $0 == 49 }) else { return nil }
        if Array(tradingDays.utf8)[ordinal - 1] == 48 { return [] }
        if let special = sessionOverrides[date] { return special }
        switch market {
        case "CN_A": return [.init(open: "09:30", close: "11:30"), .init(open: "13:00", close: "15:00")]
        case "US": return [.init(open: "09:30", close: "16:00")]
        case "HK": return [.init(open: "09:30", close: "12:00"), .init(open: "13:00", close: "16:00")]
        default: return nil
        }
    }

    static func sessions(_ calendars: [Self], market: String, date: String) -> [Session]? {
        calendars.first { $0.market == market && String($0.year) == String(date.prefix(4)) }?.sessions(on: date)
    }

    static func instant(market: String, date: String, time: String) -> Date? {
        let formatter = formatter(market: market)
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: date + " " + time)
    }

    static func lastClosed(_ calendars: [Self], market: String, now: Date) -> Date? {
        let formatter = formatter(market: market)
        guard var day = formatter.date(from: formatter.string(from: now)) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = formatter.timeZone
        for _ in 0..<367 {
            let date = formatter.string(from: day)
            guard let sessions = sessions(calendars, market: market, date: date) else { return nil }
            if let last = sessions.last, let close = instant(market: market, date: date, time: last.close), close <= now {
                return InvestmentBook.snapshotDateFormatter().date(from: date)
            }
            guard let previous = calendar.date(byAdding: .day, value: -1, to: day) else { return nil }
            day = previous
        }
        return nil
    }

    /// Hong Kong publishes daily closes around 18:00, including half-day sessions.
    /// Other equity markets become queryable one hour after their actual close.
    static func dailyQuoteTime(_ calendars: [Self], market: String, date: String) -> Date? {
        guard let last = sessions(calendars, market: market, date: date)?.last,
              let close = instant(market: market, date: date, time: last.close) else { return nil }
        if market == "HK" {
            guard let publication = instant(market: market, date: date, time: "18:00") else { return nil }
            return max(close, publication)
        }
        return close.addingTimeInterval(3600)
    }

    static func lastDailyQuoteDay(_ calendars: [Self], market: String, now: Date) -> Date? {
        guard let day = lastClosed(calendars, market: market, now: now) else { return nil }
        let date = InvestmentBook.snapshotDateFormatter().string(from: day)
        guard let available = dailyQuoteTime(calendars, market: market, date: date) else { return nil }
        if available <= now { return day }
        guard let midnight = instant(market: market, date: date, time: "00:00") else { return nil }
        return lastClosed(calendars, market: market, now: midnight.addingTimeInterval(-1))
    }

    static func isOpen(_ calendars: [Self], market: String, now: Date) -> Bool {
        let date = formatter(market: market).string(from: now)
        return (sessions(calendars, market: market, date: date) ?? []).contains { session in
            guard let open = instant(market: market, date: date, time: session.open),
                  let close = instant(market: market, date: date, time: session.close) else { return false }
            return open <= now && now < close
        }
    }
}

enum InvestmentEventKind: String, Codable {
    case deposit = "转入", withdrawal = "提取", adjustment = "余额调整"
    case opening = "首次录入", buy = "买入", sell = "卖出"
    case transferOut = "划出", transferIn = "划入", income = "收益"
    case dividend = "现金分红", bonusShares = "送股"
    case stakingReward = "质押奖励", spotAdjustment = "现货余额调整"
    case marginTransfer = "保证金划转"
    case derivativeSettlement = "实际结算"
    case insuranceWithdrawal = "部分提取"
    case costAdjustment = "成本价调整"
}

struct InvestmentEvent: Codable, Equatable, Identifiable {
    var id = UUID()
    var day: Date
    var kind: InvestmentEventKind
    var assetID: UUID?
    var amount: Decimal = 0
    var quantity: Decimal = 0
    var price: Decimal = 0
    var margin: Decimal = 0
    // Reported product balance after a cash movement or valuation update.
    var settledAmount: Decimal?
    var fee: Decimal?
    var transferAccountID: UUID?
    var transferID: UUID?
    var note: String?
    var version: Int?
    var createdAt: Date?
    var updatedAt: Date?

    func title(for asset: InvestmentAsset?) -> String {
        if kind == .marginTransfer { return amount > 0 ? "增加保证金" : "减少保证金" }
        return asset?.transactionTitle(kind) ?? kind.rawValue
    }
}

struct InvestmentAccount: Codable, Identifiable {
    var id = UUID()
    var name: String
    var currency: InvestmentCurrency
    var events: [InvestmentEvent] = []
    var type: InvestmentAccountType
    var archivedAt: Date?

    var isArchived: Bool { archivedAt != nil }
    /// The final account close is reused by later portfolio days, never copied into new rows.
    func snapshotDay(on day: Date) -> Date {
        guard let archivedAt, archivedAt < day else { return day }
        return InvestmentBook.day(archivedAt)
    }
    var earliest: Date? { events.map(\.day).min() }
    var kinds: [InvestmentKind] { type.kinds(in: currency) }
    var allowsStockConnect: Bool { currency == .cny && type == .securities }
}

extension InvestmentBook {
    mutating func annotateNewEvents(comparedTo previous: InvestmentBook, note: String) throws {
        guard note.utf8.count <= 16_384 else { throw InvestmentError.invalid("备注内容过长，请控制在 16 KB 以内。") }
        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = Dictionary(uniqueKeysWithValues: previous.accounts.map { ($0.id, Set($0.events.map(\.id))) })
        for index in accounts.indices {
            let known = old[accounts[index].id] ?? []
            for eventIndex in accounts[index].events.indices where !known.contains(accounts[index].events[eventIndex].id) {
                accounts[index].events[eventIndex].note = trimmed.isEmpty ? nil : trimmed
            }
        }
    }
}

extension InvestmentBook {
    func visibleAccounts(showArchived: Bool) -> [InvestmentAccount] {
        accounts.filter { showArchived || !$0.isArchived }
    }

    mutating func reorderAccounts(_ orderedIDs: [UUID]) throws {
        let ids = Set(orderedIDs)
        let ordered = orderedIDs.compactMap { account($0) }
        guard ids.count == orderedIDs.count, ordered.count == orderedIDs.count else {
            throw InvestmentError.invalid("账户列表已变更，请重新调整顺序。")
        }
        var next = ordered.makeIterator()
        for index in accounts.indices where ids.contains(accounts[index].id) {
            if let account = next.next() { accounts[index] = account }
        }
    }

    func requireActive(accountID: UUID) throws {
        guard let account = account(accountID) else { throw InvestmentError.invalid("找不到投资账户。") }
        guard !account.isArchived else { throw InvestmentError.invalid("账户已归档，请先撤销归档再记账。") }
    }

    func positionIsEmpty(_ position: InvestmentPosition, assetID: UUID) -> Bool {
        let balanceIsZero = asset(assetID)?.kind.usesBalance == true
            ? position.depositBalance == 0 : position.quantity == 0
        return balanceIsZero && position.margin == 0
    }

    func archiveBlocker(accountID: UUID) -> String? {
        guard let account = account(accountID) else { return "找不到投资账户。" }
        guard let ledger = try? ledger(account) else { return "无法核对余额，请先检查账户流水。" }
        return ledger.cash == 0 && ledger.positions.allSatisfy({ positionIsEmpty($0.value, assetID: $0.key) })
            ? nil : "账户现金和全部持仓余额、占用保证金必须全部为 0 才能归档。"
    }

    mutating func setArchived(_ archived: Bool, accountID: UUID, at date: Date = .now) throws {
        guard let index = accounts.firstIndex(where: { $0.id == accountID }) else {
            throw InvestmentError.invalid("找不到投资账户。")
        }
        if archived, let reason = archiveBlocker(accountID: accountID) {
            throw InvestmentError.invalid(reason)
        }
        accounts[index].archivedAt = archived ? date : nil
        if archived {
            for i in plans.indices where plans[i].accountID == accountID {
                plans[i].enabled = false
            }
        }
    }

    func deletionMessage(accountID: UUID, assetID: UUID? = nil) -> String {
        guard let account = account(accountID) else { return "此操作无法撤销。" }
        let entries = account.events.filter { assetID == nil || $0.assetID == assetID }
        let plans = plans.filter { $0.accountID == accountID && (assetID == nil || $0.assetID == assetID) }
        let target = assetID.flatMap { asset($0)?.displayName }.map { "持仓「\($0)」" } ?? "账户「\(account.name)」"
        let transfers = entries.filter { $0.transferID != nil }.count
        var registrations = ""
        var deleted = self
        if (try? deleted.deleteInvestment(accountID: accountID, assetID: assetID)) != nil {
            let involved = Set(entries.compactMap(\.assetID) + plans.compactMap(\.assetID) + [assetID].compactMap { $0 })
            let removed = involved.filter { deleted.assets[$0] == nil }.compactMap { assets[$0]?.displayName }.sorted()
            let kept = involved.filter { deleted.assets[$0] != nil }.compactMap { assets[$0]?.displayName }.sorted()
            if !removed.isEmpty { registrations += "同时删除无其他引用的标的登记及报价：" + removed.joined(separator: "、") + "。" }
            if !kept.isEmpty { registrations += "仍有其他流水、定投引用的登记继续保留：" + kept.joined(separator: "、") + "。" }
        }
        return "将永久删除\(target)及其 \(entries.count) 条交易记录"
            + (transfers > 0 ? "，并删除其他账户中对应的 \(transfers) 条划转记录" : "")
            + (plans.isEmpty ? "。" : "、\(plans.count) 项定投及执行记录。")
            + registrations + "余额和历史统计会重新计算，此操作无法撤销。"
    }

    mutating func deleteInvestment(accountID: UUID, assetID: UUID? = nil, today: Date = Self.day()) throws {
        guard let owner = account(accountID), assetID == nil || assets[assetID!] != nil else {
            throw InvestmentError.invalid("找不到要删除的账户或持仓。")
        }
        if let assetID, try ledger(owner, through: today).positions[assetID] == nil {
            throw InvestmentError.invalid("该账户没有这项持仓。")
        }
        let removed = owner.events.filter { assetID == nil || $0.assetID == assetID }
        var affectedAssets = Set(removed.compactMap(\.assetID) + [assetID].compactMap { $0 })
        var eventIDs = Set(removed.map(\.id))
        let transfers = Set(removed.compactMap(\.transferID))
        var draft = self
        var firstRemovedDay: Date?
        for i in draft.accounts.indices {
            let entries = draft.accounts[i].events.filter {
                eventIDs.contains($0.id) || $0.transferID.map { transfers.contains($0) } == true
                    || (assetID == nil && $0.transferAccountID == accountID)
            }
            eventIDs.formUnion(entries.map(\.id))
            draft.accounts[i].events.removeAll { eventIDs.contains($0.id) }
            if let first = entries.map(\.day).min() { firstRemovedDay = min(first, firstRemovedDay ?? first) }
        }
        if let firstRemovedDay {
            draft.invalidateDailySnapshots(from: firstRemovedDay)
        }
        if assetID == nil {
            draft.accounts.removeAll { $0.id == accountID }
            draft.dailySnapshots?.accountValues?.removeValue(forKey: accountID)
        }
        let planIDs = Set(draft.plans.filter {
            $0.accountID == accountID && (assetID == nil || $0.assetID == assetID)
        }.map(\.id))
        affectedAssets.formUnion(draft.plans.filter { planIDs.contains($0.id) }.compactMap(\.assetID))
        draft.plans.removeAll { planIDs.contains($0.id) }
        draft.planRuns.removeAll { planIDs.contains($0.planID) || $0.eventID.map { eventIDs.contains($0) } == true }
        // Only registrations involved in this deletion are candidates. Unrelated registrations
        // and all references from surviving records stay intact.
        var retained = Set(draft.assets.keys).subtracting(affectedAssets)
        retained.formUnion(draft.accounts.flatMap(\.events).compactMap(\.assetID))
        retained.formUnion(draft.plans.compactMap(\.assetID))
        for id in affectedAssets.subtracting(retained) {
            draft.assets.removeValue(forKey: id)
            draft.quotes.removeValue(forKey: id)
        }
        for account in draft.accounts {
            do {
                _ = try draft.ledger(account, through: today, validatingBalances: true)
            }
            catch {
                throw InvestmentError.invalid("删除后「\(account.name)」的其他流水无法成立：\(error.localizedDescription) 请先处理相关流水。")
            }
            if account.isArchived, let reason = draft.archiveBlocker(accountID: account.id) {
                throw InvestmentError.invalid("请先撤销「\(account.name)」的归档再删除持仓或关联划转。\(reason)")
            }
        }
        self = draft
    }
}

enum InvestmentPlanFrequency: String, Codable, CaseIterable, Identifiable {
    case daily, weekly, biweekly, monthly

    var id: Self { self }
    var title: String {
        switch self {
        case .daily: "每日"
        case .weekly: "每周"
        case .biweekly: "每两周"
        case .monthly: "每月"
        }
    }
}

struct InvestmentPlanSchedule: Codable, Equatable {
    let frequency: InvestmentPlanFrequency
    /// Zero for daily schedules, Monday = 1 for weekly schedules, or the calendar day of the month.
    let day: Int
    init(frequency: InvestmentPlanFrequency, day: Int) throws {
        let validDay = switch frequency {
        case .daily: day == 0
        case .weekly, .biweekly: (1...7).contains(day)
        case .monthly: (1...31).contains(day)
        }
        guard validDay else {
            throw InvestmentError.invalid("请选择有效的定投周期和执行日。")
        }
        self.frequency = frequency
        self.day = day
    }

    private enum CodingKeys: String, CodingKey { case frequency, day }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(frequency: values.decode(InvestmentPlanFrequency.self, forKey: .frequency),
                      day: values.decode(Int.self, forKey: .day))
    }

    static let weekdays = ["周一", "周二", "周三", "周四", "周五", "周六", "周日"]

    var summary: String {
        switch frequency {
        case .daily: "每日"
        case .weekly: "每" + Self.weekdays[day - 1]
        case .biweekly: "每两周 · " + Self.weekdays[day - 1]
        case .monthly: "每月 \(day) 日"
        }
    }

    func first(after date: Date) -> Date {
        let calendar = InvestmentBook.calendar
        let today = InvestmentBook.day(date)
        switch frequency {
        case .daily:
            return InvestmentBook.addDays(1, to: today)
        case .weekly, .biweekly:
            let weekday = (calendar.component(.weekday, from: today) + 5) % 7 + 1
            let offset = (day - weekday + 7) % 7
            return InvestmentBook.addDays(offset == 0 ? 7 : offset, to: today)
        case .monthly:
            let month = calendar.dateInterval(of: .month, for: today)!
            func scheduled(in start: Date) -> Date {
                let last = calendar.range(of: .day, in: .month, for: start)!.count
                return InvestmentBook.addDays(min(day, last) - 1, to: start)
            }
            let candidate = scheduled(in: month.start)
            return candidate > today ? candidate : scheduled(in: month.end)
        }
    }

    func next(after scheduledDay: Date) -> Date {
        frequency == .biweekly ? InvestmentBook.addDays(14, to: scheduledDay) : first(after: scheduledDay)
    }
}

struct InvestmentPlan: Codable, Equatable, Identifiable {
    var id = UUID()
    var accountID: UUID
    var assetID: UUID?
    var amount: Decimal
    var schedule: InvestmentPlanSchedule
    var nextDay: Date
    var enabled: Bool = true
    var lastResult: String?
}

struct InvestmentPlanRun: Codable, Hashable {
    let planID: UUID
    let day: Date
    let status: String
    let eventID: UUID?
    let executedAt: Date?
    let detail: String?
}

struct InvestmentPlanReport {
    let executed: Int
    let skipped: Int
    let waiting: Int

    var hasResults: Bool { executed + skipped + waiting > 0 }
    var message: String {
        hasResults ? "定投：已记账 \(executed) 期，已跳过 \(skipped) 期，等待报价 \(waiting) 期。" : "定投：暂无到期任务。"
    }
}

struct InvestmentPosition {
    var quantity: Decimal = 0
    var netCost: Decimal = 0
    var realized: Decimal = 0
    var margin: Decimal = 0
    var contractEntry: Decimal = 0
    var lastEntry: Decimal?
    var depositBalance: Decimal?
    var settledDay: Date?
    var settledPrice: Decimal?
    var insuranceValue: InvestmentQuote?
    var insuranceWithdrawalDay: Date?

    func value(at price: Decimal, asset: InvestmentAsset) -> Decimal {
        let face = price * quantity * asset.multiplier
        return asset.kind.usesMargin ? margin + (face - contractEntry) * asset.priceDirection : face
    }
}

struct InvestmentCashRow: Identifiable {
    var event: InvestmentEvent
    var change: Decimal
    var balance: Decimal
    var id: UUID { event.id }
}

struct InvestmentLedger {
    var cash: Decimal = 0
    var flows: Decimal = 0
    var cashIncome: Decimal = 0
    var positions: [UUID: InvestmentPosition] = [:]
    var cashRows: [InvestmentCashRow] = []

    mutating func transferMargin(_ amount: Decimal, for asset: InvestmentAsset) throws {
        guard var position = positions[asset.id], position.quantity > 0 else {
            throw InvestmentError.invalid("该日期没有可调整保证金的仓位。")
        }
        let margin = position.margin + amount
        guard margin >= 0 else { throw InvestmentError.invalid("减少金额不能超过该仓已占用保证金。") }

        guard cash >= amount else { throw InvestmentError.insufficientCash }
        cash -= amount
        position.netCost += amount
        position.margin = margin
        positions[asset.id] = position
    }

}

struct InvestmentValuation: Codable {
    var value: Decimal
    var gain: Decimal
    var valueUSD: Decimal? = nil

    /// Cumulative gain relative to net contributions, in the valuation currency.
    var gainRate: Decimal? {
        let netInvestment = value - gain
        return netInvestment > 0 ? gain / netInvestment : nil
    }
}

enum InvestmentError: LocalizedError {
    case invalid(String)
    case noMarketData(String)
    case insufficientCash
    case insufficientPosition

    var errorDescription: String? {
        switch self {
        case .invalid(let message), .noMarketData(let message): message
        case .insufficientCash: "该笔记录会使账户现金余额为负。"
        case .insufficientPosition: "卖出数量超过成交日可用持仓。"
        }
    }
}

struct InvestmentBook: Codable {
    var accounts: [InvestmentAccount] = []
    var assets: [UUID: InvestmentAsset] = [:]
    var quotes: [UUID: [InvestmentQuote]] = [:]
    var fx: [InvestmentCurrency: [InvestmentQuote]] = [:]
    var plans: [InvestmentPlan] = []
    var planRuns: [InvestmentPlanRun] = []
    var balanceSheet: InvestmentBalanceLedger? = nil
    var dailySnapshots: InvestmentDailySnapshots? = nil
    var usesServerSnapshots = false
    // Runtime valuation context supplied by the existing server/disk state.
    // Calendars remain persisted only in InvestmentServerState, not a second cache.
    var tradingCalendars: [InvestmentTradingCalendar] = []
    private enum CodingKeys: String, CodingKey {
        case accounts, assets, quotes, fx, plans, planRuns, balanceSheet, dailySnapshots, usesServerSnapshots
    }

    // Use one accounting day across the ledger and date-only market data.
    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 8 * 3600)!
        calendar.firstWeekday = 2
        return calendar
    }
    static func day(_ date: Date = .now) -> Date { calendar.startOfDay(for: date) }
    static func addDays(_ count: Int, to date: Date) -> Date {
        calendar.date(byAdding: .day, value: count, to: date) ?? date
    }

    var earliest: Date? { accounts.compactMap(\.earliest).min() }
    func account(_ id: UUID) -> InvestmentAccount? { accounts.first { $0.id == id } }

    func plans(for accountID: UUID) -> [InvestmentPlan] {
        plans.filter { $0.accountID == accountID }
    }
    func asset(_ id: UUID?) -> InvestmentAsset? { id.flatMap { assets[$0] } }

    mutating func register(_ asset: InvestmentAsset) throws -> UUID {
        guard !asset.code.isEmpty, !asset.name.isEmpty, asset.multiplier > 0,
              !asset.code.contains(","), !asset.market.contains(",") else {
            throw InvestmentError.invalid("请输入有效的名称、代码和合约乘数。")
        }
        if let known = assets.values.first(where: { $0.matches(asset) }) {
            guard known.multiplier == asset.multiplier else {
                throw InvestmentError.invalid("该标的已经使用不同的合约乘数。")
            }
            var linked = known
            if asset.kind.requiresCatalog { linked.name = asset.name }
            assets[known.id] = linked
            return known.id
        }
        assets[asset.id] = asset
        return asset.id
    }

    func orderedEvents(_ account: InvestmentAccount, through day: Date) -> [InvestmentEvent] {
        account.events.enumerated().filter { $0.element.day <= day }
            .sorted {
                if $0.element.day != $1.element.day { return $0.element.day < $1.element.day }
                // Records have a date, not an intraday execution time. A cash top-up
                // backfilled on that date is available to that day's payments.
                let leftFunding = $0.element.kind == .deposit || $0.element.kind == .transferIn
                let rightFunding = $1.element.kind == .deposit || $1.element.kind == .transferIn
                if leftFunding != rightFunding { return leftFunding }
                return $0.offset < $1.offset
            }
            .map(\.element)
    }

    func eventTitle(_ event: InvestmentEvent, accountID: UUID? = nil) -> String {
        let asset = asset(event.assetID)
        guard asset?.kind == .insurance, event.kind == .buy,
              let owner = accountID.flatMap({ account($0) }) ?? accounts.first(where: { $0.events.contains { $0.id == event.id } }) else {
            return event.title(for: asset)
        }
        let hasPremium = orderedEvents(owner, through: event.day).prefix { $0.id != event.id }.contains {
            $0.assetID == event.assetID && ($0.kind == .buy || $0.kind == .opening)
        }
        return hasPremium ? "续期保费" : "首期保费"
    }

    func ledger(_ account: InvestmentAccount, through day: Date = Self.day(), includeRows: Bool = false,
                validatingBalances: Bool = false) throws -> InvestmentLedger {
        var ledger = InvestmentLedger()
        let events = orderedEvents(account, through: day)
        try replay(events[...], currency: account.currency, into: &ledger, includeRows: includeRows, validatingBalances: validatingBalances)
        return ledger
    }

    private func replay(_ events: ArraySlice<InvestmentEvent>, currency: InvestmentCurrency,
                        into ledger: inout InvestmentLedger, includeRows: Bool = false, validatingBalances: Bool = false) throws {
        for event in events {
            let before = ledger.cash
            switch event.kind {
            case .costAdjustment:
                guard let asset = asset(event.assetID), [.stock, .etf, .fund].contains(asset.kind),
                      asset.settlementCurrency == currency, var position = ledger.positions[asset.id],
                      position.quantity > 0, !event.price.isNaN else {
                    throw InvestmentError.invalid("该日期没有可调整成本的股票、ETF 或基金持仓。")
                }
                let cost = position.quantity * event.price * asset.multiplier
                // Like opening balances, this corrects the invested basis without
                // moving cash. Existing gain/return calculations use that basis.
                ledger.flows += cost - position.netCost
                position.netCost = cost
                ledger.positions[asset.id] = position
            case .deposit, .withdrawal, .transferOut, .transferIn:
                ledger.cash += event.amount
                ledger.flows += event.amount
            case .adjustment:
                if let id = event.assetID, assets[id]?.kind.usesBalance == true {
                    guard var position = ledger.positions[id], let balance = event.settledAmount, balance >= 0 else {
                        throw InvestmentError.invalid("找不到标的记录，或调整后余额无效。")
                    }
                    position.depositBalance = balance
                    position.quantity = balance > 0 ? 1 : 0
                    ledger.positions[id] = position
                    continue
                }
                ledger.cash += event.amount
                ledger.cashIncome += event.amount
            case .marginTransfer:
                guard let asset = asset(event.assetID), asset.kind.usesMargin else {
                    throw InvestmentError.invalid("找不到保证金划转对应的合约。")
                }
                try ledger.transferMargin(event.amount, for: asset)
            case .derivativeSettlement:
                guard let asset = asset(event.assetID), asset.kind == .future,
                      var position = ledger.positions[asset.id], position.quantity > 0 else {
                    throw InvestmentError.invalid("该日期没有可以日结的期货仓位。")
                }
                ledger.cash += event.amount
                position.realized += event.amount
                position.contractEntry = asset.contractExposure(quantity: position.quantity, price: event.price)
                position.settledDay = event.day
                position.settledPrice = event.price
                ledger.positions[asset.id] = position
            case .income, .dividend:
                guard let id = event.assetID, var position = ledger.positions[id] else {
                    throw InvestmentError.invalid("找不到该产品的持仓记录。")
                }
                ledger.cash += event.amount
                // Closing the position realizes its remaining net cost, including dividends.
                // A dividend paid after closing must not reduce the next position's cost.
                if event.kind == .dividend && position.quantity > 0 {
                    position.netCost -= event.amount
                } else {
                    position.realized += event.amount
                }
                if event.kind == .income, assets[id]?.kind.usesBalance == true, let balance = event.settledAmount {
                    position.depositBalance = balance
                    position.quantity = balance > 0 ? 1 : 0
                }
                ledger.positions[id] = position
            case .insuranceWithdrawal:
                guard let id = event.assetID, let asset = assets[id], asset.kind == .insurance,
                      var position = ledger.positions[id], position.quantity > 0,
                      event.amount > 0, event.settledAmount.map({ $0 >= 0 }) ?? true else {
                    throw InvestmentError.invalid("该日期没有有效保单，或提取金额、提取后现金价值无效。")
                }
                let prior = positionQuote(for: asset, on: event.day, requiresDailyPrices: false, position: position)
                let estimated = prior.map { $0.price - event.amount }.flatMap { $0 >= 0 ? $0 : nil }
                let balance = event.settledAmount ?? estimated
                ledger.cash += event.amount
                position.realized += event.amount
                position.insuranceValue = balance.map { InvestmentQuote(day: event.day, price: $0,
                    source: event.settledAmount == nil ? "按提取金额扣减" : "部分提取后现金价值") }
                position.insuranceWithdrawalDay = event.day
                ledger.positions[id] = position
            case .bonusShares, .stakingReward, .spotAdjustment:
                guard let id = event.assetID, var position = ledger.positions[id] else {
                    throw InvestmentError.invalid("找不到该标的的持仓记录。")
                }
                position.quantity += event.quantity
                guard position.quantity >= 0 else { throw InvestmentError.insufficientPosition }
                if position.quantity == 0 {
                    position.realized -= position.netCost
                    position.netCost = 0
                }
                ledger.positions[id] = position
                continue
            case .opening, .buy, .sell:
                guard let id = event.assetID, let asset = assets[id], asset.settlementCurrency == currency else {
                    throw InvestmentError.invalid("标的与账户币种不一致。")
                }
                if asset.kind.usesBalance {
                    var position = ledger.positions[id] ?? InvestmentPosition()
                    if event.kind == .sell && position.quantity == 0 { throw InvestmentError.insufficientPosition }
                    let change = event.kind == .sell ? -event.price : event.price
                    let current = position.depositBalance ?? 0
                    if asset.kind == .generic, event.kind == .sell, event.price > current { throw InvestmentError.insufficientPosition }
                    let expected = current + change
                    let balance = event.settledAmount ?? (asset.kind == .generic ? expected : (event.kind == .sell ? 0 : expected))
                    guard balance >= 0, asset.kind != .generic || ledger.positions[id] == nil || balance == expected else {
                        throw InvestmentError.invalid("投入和取出后余额须与资金变动一致，请通过调整余额记录盈亏。")
                    }
                    if event.kind == .opening { ledger.flows += change } else { ledger.cash -= change }
                    position.netCost += change
                    position.depositBalance = balance
                    position.quantity = balance > 0 ? 1 : 0
                    if event.kind == .sell, balance == 0 {
                        position.realized -= position.netCost
                        position.netCost = 0
                    }
                    ledger.positions[id] = position
                } else {
                    var position = ledger.positions[id] ?? InvestmentPosition()
                    if event.kind == .sell {
                        let cashValue = try cashTradeValue(event, asset: asset)
                        guard position.quantity >= event.quantity else { throw InvestmentError.insufficientPosition }
                        var proceeds = cashValue
                        if asset.kind.usesMargin {
                            let releasedMargin = position.margin * event.quantity / position.quantity
                            let releasedEntry = position.contractEntry * event.quantity / position.quantity
                            proceeds = releasedMargin + (cashValue - releasedEntry) * asset.priceDirection
                            position.margin -= releasedMargin
                            position.contractEntry -= releasedEntry
                        }
                        proceeds = InvestmentPrecision.rounded(proceeds - (event.fee ?? 0))
                        ledger.cash += proceeds
                        position.netCost -= proceeds
                        position.quantity -= event.quantity
                        if position.quantity == 0 {
                            position.realized -= position.netCost
                            position.netCost = 0
                            position.margin = 0
                            position.contractEntry = 0
                        }
                    } else {
                        let purchase = try cashPurchase(event, asset: asset)
                        if asset.kind == .insurance, event.kind == .opening, position.quantity > 0 {
                            throw InvestmentError.invalid("该保单已录入，请记一笔续缴保费。")
                        }
                        if event.kind == .opening { ledger.flows += purchase.debit } else { ledger.cash -= purchase.debit }
                        if asset.kind.usesMargin {
                            position.margin += purchase.margin
                            position.contractEntry += purchase.value
                        }
                        position.netCost += purchase.debit
                        if asset.kind == .insurance {
                            position.quantity = 1
                        } else {
                            position.quantity += event.quantity
                            if event.kind == .buy { position.lastEntry = event.price }
                        }
                    }
                    ledger.positions[id] = position
                }
            }
            guard !validatingBalances || ledger.cash >= 0 else { throw InvestmentError.insufficientCash }
            if includeRows, event.kind != .opening {
                ledger.cashRows.append(InvestmentCashRow(event: event, change: ledger.cash - before, balance: ledger.cash))
            }
        }
    }

    private func cashTradeValue(_ event: InvestmentEvent, asset: InvestmentAsset) throws -> Decimal {
        if asset.isStockConnect {
            guard let amount = event.settledAmount, amount > 0 else {
                throw InvestmentError.invalid("请填写券商交割单上的清算金额（含费用的人民币总额）。")
            }
            return amount
        }
        return event.price * event.quantity * asset.multiplier
    }

    private func cashPurchase(_ event: InvestmentEvent, asset: InvestmentAsset) throws -> (value: Decimal, margin: Decimal, debit: Decimal) {
        let value = try cashTradeValue(event, asset: asset)
        let margin = event.margin * event.quantity
        let debit = InvestmentPrecision.rounded((asset.kind.usesMargin ? margin : value) + (event.fee ?? 0))
        return (value, margin, debit)
    }

    mutating func post(_ event: InvestmentEvent, accountID: UUID, today: Date = Self.day(), autoFundCash: Bool = false) throws {
        try write(event, accountID: accountID, today: today, autoFundCash: autoFundCash, replacing: false)
    }

    private mutating func write(_ input: InvestmentEvent, accountID: UUID, today: Date,
                                autoFundCash: Bool = false, replacing: Bool) throws {
        var event = input
        guard (event.note?.utf8.count ?? 0) <= 16_384 else {
            throw InvestmentError.invalid("备注内容过长，请控制在 16 KB 以内。")
        }
        let now = Date.now
        guard let index = accounts.firstIndex(where: { $0.id == accountID }), event.day <= today else {
            throw InvestmentError.invalid("请选择有效的账户和记账日期。")
        }
        try requireActive(accountID: accountID)
        if let fee = event.fee, fee != 0 {
            guard fee > 0, event.kind == .buy || event.kind == .sell,
                  let asset = asset(event.assetID), asset.kind.supportsTradeFees, !asset.isStockConnect else {
                throw InvestmentError.invalid("请检查交易费用。港股通请填写已含费用的清算金额（人民币总额）。")
            }
        }
        var draft = accounts[index]
        switch event.kind {
        case .costAdjustment:
            guard let asset = asset(event.assetID), [.stock, .etf, .fund].contains(asset.kind),
                  event.amount == 0, event.quantity == 0, !event.price.isNaN,
                  abs(event.price) <= 1_000_000_000_000, event.margin == 0,
                  event.settledAmount == nil, event.fee == nil,
                  event.transferID == nil, event.transferAccountID == nil,
                  replacing ? draft.events.first(where: { $0.id == event.id })?.day == event.day : event.day == today else {
                throw InvestmentError.invalid("成本调整仅能新增于今天，编辑时不可改变日期、持仓数量或现金。")
            }
            try asset.validateEntry(in: accounts[index])
            try InvestmentPrecision.validateInput(event.price, field: "成本价", rule: .unitPrice)
            if !replacing {
                let position = try ledger(draft, through: event.day).positions[asset.id]
                guard let position, position.quantity > 0 else {
                    throw InvestmentError.invalid("请先通过买卖对齐持仓数量，再调整成本价。")
                }
                guard position.netCost != position.quantity * event.price * asset.multiplier else {
                    throw InvestmentError.invalid("成本价与当前相同，无须调整。")
                }
            }
        case .insuranceWithdrawal:
            guard let asset = asset(event.assetID), asset.kind == .insurance, event.amount > 0,
                  event.settledAmount.map({ $0 >= 0 }) ?? true else {
                throw InvestmentError.invalid("请填写有效的提取金额，现金价值可留空或填写非负数。")
            }
            try asset.validateEntry(in: accounts[index])
        case .transferOut, .transferIn:
            guard event.transferID != nil, event.transferAccountID != nil,
                  event.kind == .transferOut ? event.amount < 0 : event.amount > 0 else {
                throw InvestmentError.invalid("资金划转缺少对应流水。")
            }
        case .income:
            guard let asset = asset(event.assetID), asset.kind == .wealth || asset.kind.isTermDeposit, event.amount > 0 else {
                throw InvestmentError.invalid("请输入有效的收益金额。")
            }
            if asset.kind.isTermDeposit || asset.kind == .wealth {
                guard let balance = event.settledAmount, balance >= 0 else {
                    throw InvestmentError.invalid("请输入收益到账后的标的余额。")
                }
            }
            try asset.validateEntry(in: accounts[index])
        case .marginTransfer:
            guard let asset = asset(event.assetID), asset.kind.usesMargin, event.amount != 0 else {
                throw InvestmentError.invalid("请选择合约并填写有效的保证金划转金额。")
            }
            try asset.validateEntry(in: accounts[index])
        case .derivativeSettlement:
            guard let asset = asset(event.assetID), asset.kind == .future, event.price > 0 else {
                throw InvestmentError.invalid("请填写有效的期货结算价。")
            }
            try asset.validateEntry(in: accounts[index])
        case .dividend, .bonusShares:
            guard let asset = asset(event.assetID), asset.kind.supportsCashDividends else {
                throw InvestmentError.invalid("请选择股票、ETF 或基金。")
            }
            if event.kind == .dividend {
                guard event.amount > 0 else { throw InvestmentError.invalid("请输入实际到账的分红金额。") }
            } else {
                guard asset.kind == .stock else { throw InvestmentError.invalid("只有股票可以录入送股。") }
                guard event.quantity > 0 else { throw InvestmentError.invalid("送股数量必须为正数。") }
                if !replacing || event.quantity != draft.events.first(where: { $0.id == event.id })?.quantity {
                    try asset.kind.validateTradeQuantity(event.quantity, currency: asset.currency)
                }
            }
            try asset.validateEntry(in: accounts[index])
        case .stakingReward, .spotAdjustment:
            guard let asset = asset(event.assetID), asset.kind == .crypto,
                  event.kind == .stakingReward ? event.quantity > 0 : event.quantity < 0 else {
                throw InvestmentError.invalid("请选择现货并填写有效的调整数量。")
            }
            try asset.validateEntry(in: accounts[index])
        case .adjustment where event.assetID != nil:
            guard let asset = asset(event.assetID), asset.kind.usesBalance, event.amount == 0,
                  let balance = event.settledAmount, balance >= 0 else {
                throw InvestmentError.invalid("请输入有效的标的余额。")
            }
            try asset.validateEntry(in: accounts[index])
        case .deposit, .withdrawal, .adjustment:
            guard event.amount != 0,
                  event.kind != .deposit || event.amount > 0,
                  event.kind != .withdrawal || event.amount < 0 else {
                throw InvestmentError.invalid("请输入有效的现金变动金额。")
            }
        case .opening, .buy, .sell:
            guard let asset = asset(event.assetID), event.quantity > 0,
                  event.price > 0 || (asset.kind == .insurance && event.kind == .sell && event.price == 0),
                  (asset.kind != .insurance && !asset.kind.usesBalance) || event.quantity == 1,
                  !asset.kind.usesMargin || event.kind == .sell || event.margin > 0 else {
                throw InvestmentError.invalid("请输入有效的数量、价格和保证金。")
            }
            try asset.validateEntry(in: accounts[index])
            if asset.kind.quantityInputScale(in: asset.currency) == 3,
               !replacing || event.quantity != draft.events.first(where: { $0.id == event.id })?.quantity {
                try asset.kind.validateTradeQuantity(event.quantity, currency: asset.currency)
            }
            if event.kind != .sell, asset.kind == .crypto, InvestmentStablecoin.isCashCode(asset.code) {
                throw InvestmentError.invalid("USD、USDC 和 USDT 统一计入 USD 现金余额，请在现金管理中记账。")
            }
            if asset.kind.isTermDeposit || asset.kind == .wealth {
                guard let balance = event.settledAmount, balance >= 0 else {
                    throw InvestmentError.invalid("请输入操作后的标的余额。")
                }
            }
            if autoFundCash, event.kind == .buy {
                let purchase = try cashPurchase(event, asset: asset)
                if purchase.debit > 0 {
                    draft.events.append(.init(day: event.day, kind: .deposit, amount: purchase.debit,
                                              version: 1, createdAt: now, updatedAt: now))
                }
            }
        }
        var changedDay = event.day
        if replacing {
            guard let offset = draft.events.firstIndex(where: { $0.id == event.id }) else {
                throw InvestmentError.invalid("找不到原流水。")
            }
            changedDay = min(changedDay, draft.events[offset].day)
            event.createdAt = draft.events[offset].createdAt ?? now
            event.updatedAt = now
            event.version = (draft.events[offset].version ?? 1) + 1
            draft.events[offset] = event
        } else {
            event.createdAt = now
            event.updatedAt = now
            event.version = 1
            draft.events.append(event)
        }
        _ = try ledger(draft, through: today, validatingBalances: true)
        accounts[index] = draft
        invalidateDailySnapshots(from: changedDay)
    }

    func transferCounterpart(of event: InvestmentEvent, accountID: UUID) -> (InvestmentAccount, InvestmentEvent)? {
        guard let transferID = event.transferID, let targetID = event.transferAccountID,
              let target = account(targetID),
              let other = target.events.first(where: {
                  $0.transferID == transferID && $0.transferAccountID == accountID &&
                  (($0.kind == .transferOut && event.kind == .transferIn) ||
                   ($0.kind == .transferIn && event.kind == .transferOut))
              }) else { return nil }
        return (target, other)
    }

    mutating func replaceEvent(_ original: InvestmentEvent, with edited: InvestmentEvent, accountID: UUID,
                               counterpartAmount: Decimal? = nil, today: Date = Self.day()) throws {
        guard let owner = account(accountID), owner.events.contains(where: { $0.id == original.id && $0.version == original.version }),
              original.id == edited.id,
              (original.kind == edited.kind || (asset(original.assetID)?.kind == .crypto &&
                [.stakingReward, .spotAdjustment].contains(original.kind) && [.stakingReward, .spotAdjustment].contains(edited.kind))),
              original.assetID == edited.assetID,
              original.transferID == edited.transferID, original.transferAccountID == edited.transferAccountID else {
            throw InvestmentError.invalid("原流水已变更，请重新打开。")
        }
        var draft = self
        if edited.kind == .transferIn || edited.kind == .transferOut {
            guard let (target, existing) = transferCounterpart(of: original, accountID: accountID) else {
                throw InvestmentError.invalid("找不到划转的另一笔流水。")
            }
            var other = existing
            other.day = edited.day
            if original.note != edited.note { other.note = edited.note }
            if owner.currency == target.currency {
                other.amount = -edited.amount
            } else if let counterpartAmount {
                other.amount = counterpartAmount
            }
            try draft.write(other, accountID: target.id, today: today, replacing: true)
        }
        try draft.write(edited, accountID: accountID, today: today, replacing: true)
        self = draft
    }

    mutating func deleteEvent(_ event: InvestmentEvent, accountID: UUID, today: Date = Self.day()) throws {
        try requireActive(accountID: accountID)
        guard account(accountID)?.events.contains(where: { $0.id == event.id && $0.version == event.version }) == true else {
            throw InvestmentError.invalid("原流水已变更，请重新打开。")
        }
        var draft = self
        var removed = [(accountID, event)]
        if event.kind == .transferIn || event.kind == .transferOut {
            guard let (target, other) = transferCounterpart(of: event, accountID: accountID) else {
                throw InvestmentError.invalid("找不到划转的另一笔流水。")
            }
            removed.append((target.id, other))
        }
        for (id, entry) in removed {
            try draft.requireActive(accountID: id)
            guard let index = draft.accounts.firstIndex(where: { $0.id == id }) else { continue }
            draft.accounts[index].events.removeAll { $0.id == entry.id }
            _ = try draft.ledger(draft.accounts[index], through: today, validatingBalances: true)
            draft.invalidateDailySnapshots(from: entry.day)
        }
        self = draft
    }

    mutating func recordDistribution(assetID: UUID, accountID: UUID, cash: Decimal, shares: Decimal = 0, on date: Date) throws {
        guard cash >= 0, shares >= 0, cash > 0 || shares > 0 else {
            throw InvestmentError.invalid(asset(assetID)?.kind == .stock ? "请填写分红金额或送股股数。" : "请输入实际到账的分红金额。")
        }
        let day = Self.day(date)
        var draft = self
        if cash > 0 {
            try draft.post(.init(day: day, kind: .dividend, assetID: assetID, amount: cash), accountID: accountID)
        }
        if shares > 0 {
            try draft.post(.init(day: day, kind: .bonusShares, assetID: assetID, quantity: shares), accountID: accountID)
        }
        self = draft
    }

    mutating func adjustSpotBalance(assetID: UUID, accountID: UUID, balance: Decimal, on date: Date) throws {
        let day = Self.day(date)
        guard balance >= 0, let account = account(accountID),
              let position = try ledger(account, through: day).positions[assetID] else {
            throw InvestmentError.invalid("请选择已有现货持仓并填写调整后余额。")
        }
        try InvestmentKind.crypto.validateTradeQuantity(balance, currency: .usd)
        let change = balance - position.quantity
        guard change != 0 else { throw InvestmentError.invalid("调整后余额与账面数量相同。") }
        let kind: InvestmentEventKind = change > 0 ? .stakingReward : .spotAdjustment
        try post(.init(day: day, kind: kind, assetID: assetID, quantity: change), accountID: accountID)
    }

    mutating func adjustAssetBalance(assetID: UUID, accountID: UUID, balance: Decimal, on date: Date) throws {
        let day = Self.day(date)
        guard balance >= 0, let asset = asset(assetID), asset.kind.usesBalance,
              let account = account(accountID), let position = try ledger(account, through: day).positions[assetID] else {
            throw InvestmentError.invalid("请选择已有标的并填写调整后余额。")
        }
        guard balance != position.depositBalance else { throw InvestmentError.invalid("调整后余额与账面余额相同。") }
        try post(.init(day: day, kind: .adjustment, assetID: assetID, settledAmount: balance), accountID: accountID)
    }

    mutating func transfer(from sourceID: UUID, to targetID: UUID, amount: Decimal, remaining: Decimal,
                           received: Decimal? = nil, on day: Date = Self.day()) throws {
        guard sourceID != targetID, let source = account(sourceID), let target = account(targetID), amount > 0 else {
            throw InvestmentError.invalid("请选择不同的目标账户并填写划出金额。")
        }
        let incoming: Decimal
        if source.currency == target.currency {
            incoming = amount
        } else {
            guard let received, received > 0 else {
                throw InvestmentError.invalid("跨币种划转请填写目标账户实际到账金额。")
            }
            incoming = received
        }
        let day = Self.day(day)
        let balance = try ledger(source, through: day).cash
        guard amount <= balance else { throw InvestmentError.insufficientCash }
        guard remaining == balance - amount else {
            throw InvestmentError.invalid("划出后余额应为 " + (balance - amount).formatted(.currency(code: source.currency.rawValue)) + "。")
        }
        let transferID = UUID()
        var draft = self
        try draft.post(.init(day: day, kind: .transferOut, amount: -amount, transferAccountID: targetID, transferID: transferID), accountID: sourceID)
        try draft.post(.init(day: day, kind: .transferIn, amount: incoming, transferAccountID: sourceID, transferID: transferID), accountID: targetID)
        self = draft
    }

    func quote(_ id: UUID, on day: Date = Self.day()) -> InvestmentQuote? {
        quotes[id]?.last { $0.day <= day }
    }

    func settlementUnit(for asset: InvestmentAsset) -> String {
        asset.settlementCurrency.rawValue
    }

    func quoteUnit(for asset: InvestmentAsset) -> String { asset.currency.rawValue }

    mutating func addQuotes(_ values: [InvestmentQuote], assetID: UUID) {
        let previous = quotes[assetID] ?? []
        let allowed = values.filter { $0.source != "手动录入" || assets[assetID]?.kind.supportsManualQuote == true }
        let updated = Self.merge(previous, allowed, allowZero: assets[assetID]?.kind == .insurance)
        quotes[assetID] = updated
        if dailySnapshots != nil, let asset = assets[assetID] {
            func historical(_ quote: InvestmentQuote) -> Bool {
                if asset.kind.isManual { return true }
                if asset.usesUSEquityClose || asset.kind == .crypto { return quote.isDailyClose == true }
                return quote.isDailyClose != false
            }
            if let changed = Self.firstChangedQuoteDay(previous.filter(historical), updated.filter(historical)) {
                let valuationDay = asset.usesUSEquityClose ? Self.addDays(1, to: changed) : changed
                invalidateDailySnapshots(from: valuationDay)
            }
        }
    }

    mutating func addExchangeRates(_ values: [InvestmentQuote], for currency: InvestmentCurrency) {
        let previous = fx[currency] ?? []
        let updated = Self.mergeExchangeRates(previous, values)
        fx[currency] = updated
        if dailySnapshots != nil, let changed = Self.firstChangedQuoteDay(previous, updated) {
            invalidateDailySnapshots(from: changed)
        }
    }

    // Final daily FX observations are immutable; provisional rates can be refreshed.
    static func mergeExchangeRates(_ old: [InvestmentQuote], _ new: [InvestmentQuote]) -> [InvestmentQuote] {
        var days: [Date: InvestmentQuote] = [:]
        for quote in old + new where quote.price > 0 && !quote.price.isNaN {
            if days[quote.day]?.isDailyClose != true { days[quote.day] = quote }
        }
        return days.values.sorted { $0.day < $1.day }
    }

    private static func firstChangedQuoteDay(_ old: [InvestmentQuote], _ new: [InvestmentQuote]) -> Date? {
        // Provider attribution does not change valuation. Manual observations
        // remain distinct because they cannot satisfy a formal market close.
        for (oldQuote, newQuote) in zip(old, new) where oldQuote.day != newQuote.day ||
            oldQuote.price != newQuote.price || oldQuote.isDailyClose != newQuote.isDailyClose ||
            (oldQuote.source == "手动录入") != (newQuote.source == "手动录入") {
            return min(oldQuote.day, newQuote.day)
        }
        return old.count > new.count ? old[new.count].day : new.dropFirst(old.count).first?.day
    }

    static func merge(_ old: [InvestmentQuote], _ new: [InvestmentQuote], allowZero: Bool = false) -> [InvestmentQuote] {
        var days: [Date: InvestmentQuote] = [:]
        for quote in old + new where quote.price > 0 || (allowZero && quote.price == 0) {
            if days[quote.day]?.isDailyClose == true, quote.isDailyClose != true, quote.source != "手动录入" { continue }
            days[quote.day] = quote
        }
        return days.values.sorted { $0.day < $1.day }
    }

    func value(_ account: InvestmentAccount, on day: Date = Self.day(), requiresDailyPrices: Bool = false,
               allowsProvisionalUSBaseline: Bool = false) -> InvestmentValuation? {
        guard let ledger = try? ledger(account, through: day) else { return nil }
        return value(ledger, on: day, requiresDailyPrices: requiresDailyPrices, allowsProvisionalUSBaseline: allowsProvisionalUSBaseline)
    }

    func value(_ ledger: InvestmentLedger, on day: Date, requiresDailyPrices: Bool,
               allowsProvisionalUSBaseline: Bool = false) -> InvestmentValuation? {
        var equity = ledger.cash
        for (id, position) in ledger.positions where position.quantity > 0 {
            guard let asset = assets[id],
                  let value = positionValue(position, asset: asset, on: day, requiresDailyPrices: requiresDailyPrices,
                                            allowsProvisionalUSBaseline: allowsProvisionalUSBaseline) else { return nil }
            equity += value
        }
        return InvestmentValuation(value: equity, gain: equity - ledger.flows)
    }

    func sortedHoldingAssets(in ledger: InvestmentLedger, showsZeroPositions: Bool, on day: Date = Self.day()) -> [InvestmentAsset] {
        let holdings = ledger.positions.compactMap { id, position -> (asset: InvestmentAsset, value: Decimal?)? in
            guard showsZeroPositions || !positionIsEmpty(position, assetID: id), let asset = asset(id) else { return nil }
            return (asset, positionValue(position, asset: asset, on: day))
        }
        return holdings.sorted { lhs, rhs in
            switch (lhs.value, rhs.value) {
            case let (left?, right?) where left != right: return left > right
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                if lhs.asset.code != rhs.asset.code { return lhs.asset.code < rhs.asset.code }
                return lhs.asset.id.uuidString < rhs.asset.id.uuidString
            }
        }.map(\.asset)
    }

    func positionValue(_ position: InvestmentPosition, asset: InvestmentAsset, on day: Date = Self.day(),
                       requiresDailyPrices: Bool = false, allowsProvisionalUSBaseline: Bool = false) -> Decimal? {
        if position.quantity == 0 { return 0 }
        if asset.kind.usesBalance { return position.depositBalance }
        if asset.kind == .future, requiresDailyPrices, position.settledDay == day, let price = position.settledPrice {
            return position.value(at: price, asset: asset)
        }
        guard let quote = positionQuote(for: asset, on: day, requiresDailyPrices: requiresDailyPrices, position: position,
                                        allowsProvisionalUSBaseline: allowsProvisionalUSBaseline) else { return nil }
        let value = position.value(at: quote.price, asset: asset)
        if !asset.isStockConnect { return value }
        return rateToCNY(.hkd, on: day, requiresDailyPrice: requiresDailyPrices).map { value * $0 }
    }

    func positionQuote(for asset: InvestmentAsset, on day: Date, requiresDailyPrices: Bool, position: InvestmentPosition? = nil,
                       allowsProvisionalUSBaseline: Bool = false) -> InvestmentQuote? {
        if asset.kind == .insurance, let withdrawalDay = position?.insuranceWithdrawalDay, withdrawalDay <= day {
            let manual = valuationQuote(quotes[asset.id], on: day, requiresDailyPrice: false, continuous: false)
            // A transaction's remaining value supersedes an earlier or same-day manual valuation.
            if let manual, manual.day > withdrawalDay { return manual }
            return position?.insuranceValue ?? InvestmentQuote(day: day, price: 0, source: "未录入现金价值，按零估值")
        }
        let continuous = asset.kind == .crypto
        let isMarketAsset = continuous || !asset.kind.isManual
        if requiresDailyPrices, asset.kind == .stock || asset.kind == .etf {
            guard let session = requiredClosingSession(for: asset, on: day) else { return nil }
            return quotes[asset.id]?.last {
                $0.day == session && $0.price > 0 && $0.source != "手动录入" &&
                    ($0.isDailyClose == true || (asset.usesUSEquityClose && allowsProvisionalUSBaseline && $0.isDailyClose == false))
            }
        }
        let quote = valuationQuote(quotes[asset.id], on: day,
                                   requiresDailyPrice: requiresDailyPrices && isMarketAsset, continuous: continuous)
        if asset.kind == .insurance, quote == nil {
            return InvestmentQuote(day: day, price: 0, source: "未录入现金价值，按零估值")
        }
        return quote
    }

    func portfolio(on day: Date, currency: InvestmentCurrency = .cny, requiresDailyPrices: Bool = false,
                   allowsProvisionalUSBaseline: Bool = false) -> InvestmentValuation? {
        portfolio(on: day, currency: currency, requiresDailyPrices: requiresDailyPrices) { index in
            value(accounts[index], on: day, requiresDailyPrices: requiresDailyPrices,
                  allowsProvisionalUSBaseline: allowsProvisionalUSBaseline)
        }
    }

    func portfolio(on day: Date, currency: InvestmentCurrency, requiresDailyPrices: Bool,
                   accountValue: (Int) -> InvestmentValuation?) -> InvestmentValuation? {
        let destinationRate = rateToCNY(currency, on: day, requiresDailyPrice: requiresDailyPrices)
        var native = InvestmentValuation(value: 0, gain: 0)
        var converted = InvestmentValuation(value: 0, gain: 0)
        for (index, account) in accounts.enumerated() {
            guard let local = accountValue(index) else { return nil }
            if local.value == 0, local.gain == 0 { continue }
            if account.currency == currency {
                native.value += local.value
                native.gain += local.gain
            } else {
                guard let rate = rateToCNY(account.currency, on: day, requiresDailyPrice: requiresDailyPrices),
                      destinationRate != nil else { return nil }
                converted.value += local.value * rate
                converted.gain += local.gain * rate
            }
        }
        guard let rate = destinationRate else { return native }
        return InvestmentValuation(value: native.value + converted.value / rate,
                                   gain: native.gain + converted.gain / rate)
    }

    func portfolioHistory(on dates: [Date], currency: InvestmentCurrency = .cny, requiresDailyPrices: Bool = false,
                          accountValues: ((Date, UUID, InvestmentAccountDay) -> Void)? = nil) -> [Date: InvestmentValuation] {
        var history: [Date: InvestmentValuation] = [:]
        let accountStarts = accounts.map(\.earliest)
        history.reserveCapacity(dates.count)
        visitDailyLedgers(on: dates) { day, ledgers in
            let values = ledgers.map { value($0, on: day, requiresDailyPrices: requiresDailyPrices) }
            if let accountValues {
                for index in accounts.indices {
                    guard let first = accountStarts[index], day >= first,
                          accounts[index].snapshotDay(on: day) == day else { continue }
                    let cash = ledgers[index].cash
                    accountValues(day, accounts[index].id, InvestmentAccountDay(
                        cash: cash, holdings: values[index].map { $0.value - cash }, gain: values[index]?.gain))
                }
            }
            history[day] = portfolio(on: day, currency: currency, requiresDailyPrices: requiresDailyPrices) { index in
                values[index]
            }
        }
        return Task.isCancelled ? [:] : history
    }

    func visitDailyLedgers(on dates: [Date], visit: (Date, [InvestmentLedger]) -> Void) {
        let days = Set(dates).sorted()
        guard let last = days.last, !Task.isCancelled else { return }
        let histories = accounts.map { orderedEvents($0, through: last) }
        var cursors = Array(repeating: 0, count: accounts.count)
        var ledgers = Array(repeating: InvestmentLedger(), count: accounts.count)
        for day in days {
            guard !Task.isCancelled else { return }
            do {
                for index in accounts.indices {
                    let events = histories[index]
                    let first = cursors[index]
                    var end = first
                    while end < events.count, events[end].day <= day { end += 1 }
                    if end > first {
                        try replay(events[first..<end], currency: accounts[index].currency, into: &ledgers[index])
                        cursors[index] = end
                    }
                }
            } catch {
                // The same invalid event also prevents valuation on subsequent days.
                break
            }
            visit(day, ledgers)
        }
    }

    func dailyGains(from first: Date, through last: Date) -> [Date: Decimal] {
        guard let earliest, last >= max(first, earliest) else { return [:] }
        var day = Self.addDays(-1, to: max(first, earliest))
        var days: [Date] = []
        while day <= last {
            days.append(day)
            day = Self.addDays(1, to: day)
        }
        let history = dailyPortfolio(on: days)
        var gains: [Date: Decimal] = [:]
        for (previous, current) in zip(days, days.dropFirst()) {
            let previousGain: Decimal? = previous < earliest ? 0 : history[previous]?.gain
            if let previousGain, let currentGain = history[current]?.gain {
                gains[current] = currentGain - previousGain
            }
        }
        return gains
    }

    /// Live estimates serve today's overview, calendar cell and daily breakdown;
    /// they never replace confirmed historical valuations or saved snapshots.
    func provisionalDailyGain(on day: Date = Self.day()) -> Decimal? {
        guard let earliest, day >= earliest, let current = portfolio(on: day) else { return nil }
        let previous = Self.addDays(-1, to: day)
        if previous < earliest { return current.gain }
        return portfolio(on: previous, requiresDailyPrices: true, allowsProvisionalUSBaseline: true).map { current.gain - $0.gain }
    }

    func convert(_ amount: Decimal, from source: InvestmentCurrency, to destination: InvestmentCurrency,
                 on day: Date = Self.day()) -> Decimal? {
        if source == destination || amount == 0 { return amount }
        guard let sourceRate = rateToCNY(source, on: day),
              let destinationRate = rateToCNY(destination, on: day) else { return nil }
        return amount * sourceRate / destinationRate
    }

    private func valuationQuote(_ quotes: [InvestmentQuote]?, on day: Date, requiresDailyPrice: Bool,
                                continuous: Bool = false) -> InvestmentQuote? {
        // Carry the last valid observation through any missing days, without inventing
        // dated quotes or allowing future/provisional prices to fill historical closes.
        quotes?.last {
            $0.day <= day && (!requiresDailyPrice || day == Self.day() ||
                (continuous ? $0.isDailyClose == true : $0.isDailyClose != false))
        }
    }

    /// A final snapshot is valued at the end of its Beijing accounting day.
    /// A missing calendar or the exact required close is a gap, never a fallback.
    func requiredClosingSession(for asset: InvestmentAsset, on day: Date) -> Date? {
        guard let market = InvestmentTradingCalendar.market(for: asset) else { return nil }
        let boundary = Self.addDays(1, to: Self.day(day)).addingTimeInterval(-0.001)
        return InvestmentTradingCalendar.lastClosed(tradingCalendars, market: market, now: boundary)
    }

    func rateToCNY(_ currency: InvestmentCurrency, on day: Date, requiresDailyPrice: Bool = false) -> Decimal? {
        if currency == .cny { return 1 }
        // Missing days carry forward the latest available rate. Historical
        // snapshots exclude provisional observations until they are finalized.
        return fx[currency]?.last(where: {
            $0.day <= day && $0.price > 0 &&
                (!requiresDailyPrice || day >= Self.day() || $0.isDailyClose != false)
        })?.price
    }

    @discardableResult
    mutating func runPlans(through today: Date = Self.addDays(-1, to: Self.day())) -> Bool {
        let originalPlans = plans, originalRuns = planRuns
        for i in plans.indices where account(plans[i].accountID)?.isArchived == true { plans[i].enabled = false }
        var waiting = Set<UUID>()
        while let due = plans.filter({ $0.enabled && $0.nextDay <= today && !waiting.contains($0.id) })
            .map({ duePlan($0, through: today) })
            .min(by: { lhs, rhs in
                if lhs.day != rhs.day { return lhs.day < rhs.day }
                return lhs.plan.assetID == nil && rhs.plan.assetID != nil
            }), let index = plans.firstIndex(where: { $0.id == due.plan.id }) {
            guard due.next > due.plan.nextDay else {
                plans[index].enabled = false
                plans[index].lastResult = "执行日期无效，任务已暂停。"
                continue
            }
            if planRuns.contains(where: { $0.planID == due.plan.id && $0.day == due.plan.nextDay && $0.status != "waiting" }) {
                plans[index].nextDay = due.next
                continue
            }
            var status = due.waiting ? "waiting" : "skipped"
            var eventID: UUID?
            if let event = due.event {
                do {
                    try post(event, accountID: due.plan.accountID, today: today)
                    plans[index].lastResult = "已记账"
                    status = "executed"
                    eventID = event.id
                } catch {
                    plans[index].lastResult = "已跳过 · " + error.localizedDescription
                }
            } else {
                plans[index].lastResult = due.message
            }
            let key = planRuns.firstIndex { $0.planID == due.plan.id && $0.day == due.plan.nextDay }
            let entry = InvestmentPlanRun(planID: due.plan.id, day: due.plan.nextDay, status: status, eventID: eventID,
                                          executedAt: due.waiting ? nil : .now, detail: plans[index].lastResult)
            if let key { planRuns[key] = entry } else { planRuns.append(entry) }
            if due.waiting { waiting.insert(due.plan.id) }
            else { plans[index].nextDay = due.next }
        }
        return plans != originalPlans || planRuns != originalRuns
    }

    func planReport(since previous: [InvestmentPlanRun]) -> InvestmentPlanReport {
        let previous = Set(previous)
        let changed = planRuns.filter { !previous.contains($0) }
        let waiting = planRuns.filter { run in
            run.status == "waiting" && plans.contains { $0.id == run.planID && $0.enabled && $0.nextDay == run.day }
        }.count
        return InvestmentPlanReport(executed: changed.filter { $0.status == "executed" }.count,
                                    skipped: changed.filter { $0.status == "skipped" }.count, waiting: waiting)
    }

    private struct DuePlan {
        var plan: InvestmentPlan
        var next: Date
        var event: InvestmentEvent?
        var message: String?
        var waiting = false
        var day: Date { event?.day ?? plan.nextDay }
    }

    private func duePlan(_ plan: InvestmentPlan, through today: Date) -> DuePlan {
        let next = plan.schedule.next(after: plan.nextDay)
        var due = DuePlan(plan: plan, next: next)
        guard let id = plan.assetID else {
            due.event = InvestmentEvent(day: plan.nextDay, kind: .deposit, amount: plan.amount)
            return due
        }
        guard let asset = assets[id], asset.supportsPlan else {
            due.message = "买入标的不可用，已跳过。"
            return due
        }
        guard let quote = quotes[id]?.first(where: {
            $0.day >= plan.nextDay && $0.day < next && $0.day <= today && $0.isDailyClose != false
        }) else {
            due.waiting = next > today
            due.message = due.waiting ? "等待可用报价。" : "当期缺少报价，已跳过。"
            return due
        }
        let scale = asset.kind.quantityInputScale(in: asset.currency) ?? 0
        var exact = plan.amount / quote.price
        var quantity = Decimal()
        NSDecimalRound(&quantity, &exact, scale, .down)
        if quantity > 0 {
            due.event = InvestmentEvent(day: quote.day, kind: .buy, assetID: id, quantity: quantity, price: quote.price)
        } else {
            due.message = "金额不足以买入最小数量，已跳过。"
        }
        return due
    }
}

struct InvestmentHoldingHistoryPoint: Identifiable, Sendable {
    let day: Date
    let value: Decimal
    let segment: Int
    var id: Date { day }
}

extension InvestmentBook {
    /// Read-only audit of source records and saved snapshots. No quotes or transactions are synthesized.
    func inspectData(through today: Date = Self.day()) -> InvestmentDataReport {
        var issues: [InvestmentDataIssue] = []
        var groups: [String: Int] = [:]
        func add(_ level: InvestmentDataIssue.Level, _ title: String, location: String,
                 detail: String, day: Date, key: String = "") {
            let group = [level.rawValue, title, location, detail, key].joined(separator: "\u{1f}")
            if let index = groups[group] { issues[index].dates.append(day) }
            else {
                groups[group] = issues.count
                issues.append(.init(id: issues.count, level: level, title: title, location: location, detail: detail, dates: [day]))
            }
        }
        var eventIDs = Set<UUID>()
        var accountIDs = Set<UUID>()
        for account in accounts {
            if !accountIDs.insert(account.id).inserted {
                add(.error, "账户标识重复", location: account.name, detail: "存在相同标识的账户，请检查原始数据。", day: today)
            }
            let first = account.earliest
            let snapshotDays = dailySnapshots?.accountValues?[account.id].map { Array($0.keys) } ?? []
            for day in snapshotDays where first.map({ day < $0 }) ?? true {
                add(.notice, "账户快照超出记账范围", location: account.name,
                    detail: "存在早于账户开始日期或未记账账户的快照，请重新计算历史快照清理。", day: day)
            }
            for event in account.events {
                let location = account.name + (asset(event.assetID).map { " · " + $0.displayName } ?? "")
                if !eventIDs.insert(event.id).inserted {
                    add(.error, "交易标识重复", location: location, detail: "存在相同标识的交易记录。", day: event.day, key: event.id.uuidString)
                }
                if event.day > today {
                    add(.error, "交易日期在未来", location: location, detail: "请核对交易日期。", day: event.day, key: event.id.uuidString)
                }
                if let id = event.assetID, assets[id] == nil {
                    add(.error, "交易引用的标的不存在", location: account.name, detail: "标的标识：" + id.uuidString, day: event.day, key: event.id.uuidString)
                }
                if [.transferIn, .transferOut].contains(event.kind), transferCounterpart(of: event, accountID: account.id) == nil {
                    add(.error, "划转缺少对应流水", location: account.name, detail: "请核对另一账户的对应划转记录。", day: event.day, key: event.id.uuidString)
                }
            }
        }
        for (id, quotes) in quotes {
            for quote in quotes where quote.price.isNaN || quote.price < 0 || (quote.price == 0 && asset(id)?.kind != .insurance) {
                add(.error, "估值数据无效", location: asset(id)?.displayName ?? id.uuidString,
                    detail: "价格必须有效；只有保险现金价值允许为零。", day: quote.day)
            }
        }
        for (currency, rates) in fx {
            for quote in rates where quote.price.isNaN || quote.price <= 0 {
                add(.error, "汇率无效", location: currency.rawValue + "/CNY", detail: "汇率必须大于零。", day: quote.day)
            }
        }

        if let first = earliest, first <= today {
            let histories = accounts.map { orderedEvents($0, through: today) }
            var cursors = Array(repeating: 0, count: accounts.count)
            var ledgers = Array(repeating: InvestmentLedger(), count: accounts.count)
            var blocked = Set<Int>()
            var day = first
            while day <= today, !Task.isCancelled {
                var values: [InvestmentValuation?] = []
                for index in accounts.indices {
                    let account = accounts[index]
                    while cursors[index] < histories[index].count, histories[index][cursors[index]].day <= day {
                        let event = histories[index][cursors[index]]
                        cursors[index] += 1
                        var candidate = ledgers[index]
                        do {
                            try replay([event][...], currency: account.currency, into: &candidate, validatingBalances: true)
                            ledgers[index] = candidate
                        } catch {
                            blocked.insert(index)
                            add(.error, "交易记录无法计算", location: account.name + (asset(event.assetID).map { " · " + $0.displayName } ?? ""),
                                detail: event.kind.rawValue + "：" + error.localizedDescription + " 请修复此记录后重新检验。",
                                day: event.day, key: event.id.uuidString)
                        }
                    }
                    guard !blocked.contains(index) else { values.append(nil); continue }
                    // Today's final close is not an historical input yet. Keep
                    // validating its transactions, but audit final valuations only
                    // for completed Beijing accounting days.
                    guard day < today else { values.append(nil); continue }
                    let ledger = ledgers[index]
                    for (id, position) in ledger.positions where position.quantity > 0 {
                        guard let asset = assets[id] else { continue }
                        let location = account.name + " · " + asset.displayName
                        if positionValue(position, asset: asset, on: day, requiresDailyPrices: true) == nil {
                            let detail = asset.displayCode + "：" + missingValuationDescription(for: asset, on: day)
                            add(.error, "缺少历史估值", location: location, detail: detail, day: day)
                        } else if asset.kind == .insurance,
                                  positionQuote(for: asset, on: day, requiresDailyPrices: true, position: position)?.source == "未录入现金价值，按零估值" {
                            add(.notice, "保险现金价值按零估值", location: location,
                                detail: "未录入可用的现金价值，已按零计入资产；保费仍计入成本，盈亏可能因此为负。", day: day)
                        }
                        if asset.isStockConnect, rateToCNY(.hkd, on: day, requiresDailyPrice: true) == nil {
                            add(.error, "缺少汇率", location: location + " · HKD/CNY", detail: "该日及此前均无可用的人民币折算汇率。", day: day)
                        }
                    }
                    let local = value(ledger, on: day, requiresDailyPrices: true)
                    values.append(local)
                    let needsConversion = local.map { $0.value != 0 || $0.gain != 0 }
                        ?? (ledger.cash != 0 || ledger.flows != 0 || ledger.positions.values.contains { $0.quantity != 0 || $0.realized != 0 })
                    if account.currency != .cny, needsConversion,
                       rateToCNY(account.currency, on: day, requiresDailyPrice: true) == nil {
                        add(.error, "缺少汇率", location: account.name + " · " + account.currency.rawValue + "/CNY",
                            detail: "该日及此前均无可用的人民币折算汇率。", day: day)
                    }
                }
                if day < today {
                    let fresh = portfolio(on: day, currency: .cny, requiresDailyPrices: true) { values[$0] }
                    let saved = dailySnapshots?.values[day]
                    let usd = fresh.flatMap { value in value.value == 0 ? Decimal.zero : rateToCNY(.usd, on: day, requiresDailyPrice: true).map { value.value / $0 } }
                    if let fresh, fresh.value != 0, usd == nil {
                        add(.error, "缺少美元折算汇率", location: "整个账本 · USD/CNY", detail: "人民币总额可计算，但美元折算不完整。", day: day)
                    }
                    if saved == nil {
                        add(.error, "缺少日终快照", location: "整个账本",
                            detail: fresh == nil
                                ? "该日的估值或流水仍有缺项，因此无法生成完整总资产快照。请先处理对应标的、汇率或流水问题，再重新计算历史快照。"
                                : "该日估值输入可计算，但尚未保存完整总资产快照。请重新计算历史快照。", day: day)
                    } else if let saved, let fresh {
                        if InvestmentPrecision.rounded(saved.value) != InvestmentPrecision.rounded(fresh.value)
                            || InvestmentPrecision.rounded(saved.gain) != InvestmentPrecision.rounded(fresh.gain)
                            || (usd != nil && saved.valueUSD.map { InvestmentPrecision.rounded($0) } != usd.map { InvestmentPrecision.rounded($0) }) {
                            add(.error, "快照与当前账本不一致", location: "整个账本", detail: "请重新计算历史快照。", day: day)
                        }
                    }
                }
                day = Self.addDays(1, to: day)
            }
        }
        let end = Self.addDays(-1, to: today)
        let snapshots = dailySnapshotReport(through: end)
        return InvestmentDataReport(checkedAt: .now, firstDay: earliest, lastDay: today, accounts: accounts.count,
                                    events: accounts.reduce(0) { $0 + $1.events.count },
                                    snapshotDays: snapshots.saved,
                                    latestSnapshotDay: dailySnapshots?.values.keys.filter { $0 <= end && $0 >= (earliest ?? today) }.max(),
                                    missingSnapshotDays: snapshots.missing, issues: issues)
    }
}

extension InvestmentBook {
    // Preserve same-day sequence when viewing or moving an existing record.
    func ledgerBefore(_ event: InvestmentEvent, accountID: UUID, on date: Date? = nil) -> InvestmentLedger? {
        guard var owner = account(accountID),
              let index = owner.events.firstIndex(where: { $0.id == event.id && $0.version == event.version }) else { return nil }
        let day = Self.day(date ?? event.day)
        owner.events[index].day = day
        owner.events = Array(orderedEvents(owner, through: day).prefix { $0.id != event.id })
        return try? ledger(owner, through: day)
    }

    func positionBefore(_ event: InvestmentEvent, accountID: UUID, on date: Date? = nil) -> InvestmentPosition? {
        guard let id = event.assetID else { return nil }
        return ledgerBefore(event, accountID: accountID, on: date)?.positions[id]
    }

    func cashChange(for event: InvestmentEvent, accountID: UUID) -> Decimal? {
        guard let owner = account(accountID), let before = ledgerBefore(event, accountID: accountID) else { return nil }
        var after = before
        guard (try? replay([event][...], currency: owner.currency, into: &after)) != nil else { return nil }
        return after.cash - before.cash
    }

    func spotBalanceReplacement(_ event: InvestmentEvent, accountID: UUID, balance: Decimal, on date: Date) throws -> InvestmentEvent {
        guard asset(event.assetID)?.kind == .crypto, [.stakingReward, .spotAdjustment].contains(event.kind), balance >= 0,
              let before = positionBefore(event, accountID: accountID, on: date) else {
            throw InvestmentError.invalid("该日期没有可调整的现货持仓，请核对调整日期和余额。")
        }
        try InvestmentKind.crypto.validateTradeQuantity(balance, currency: .usd)
        let change = balance - before.quantity
        guard change != 0 else { throw InvestmentError.invalid("调整后余额与调整前相同。") }
        var edited = event
        edited.day = Self.day(date)
        edited.kind = change > 0 ? .stakingReward : .spotAdjustment
        edited.quantity = change
        return edited
    }

    func profitHistory(accountID: UUID, assetID: UUID, on dates: [Date], today: Date = Self.day()) -> [InvestmentHoldingHistoryPoint] {
        guard let account = account(accountID), let asset = asset(assetID) else { return [] }
        var scoped = self
        scoped.accounts = [account]
        var result: [InvestmentHoldingHistoryPoint] = []
        var segment = 0
        scoped.visitDailyLedgers(on: dates.filter { $0 <= today && ($0 < Self.day() || dailySnapshots?.accountValues?[accountID]?[account.snapshotDay(on: $0)]?.holdings != nil) }) { day, ledgers in
            guard let position = ledgers[0].positions[assetID] else {
                result.append(.init(day: day, value: 0, segment: segment))
                return
            }
            let pricing = day >= Self.day() ? scoped.closingValuationBook(on: day) : scoped
            guard let value = pricing.positionValue(position, asset: asset, on: day, requiresDailyPrices: true) else {
                segment += 1
                return
            }
            result.append(.init(day: day, value: value - position.netCost + position.realized, segment: segment))
        }
        return result
    }

    func holdingHistory(accountID: UUID, assetID: UUID, on dates: [Date], today: Date = Self.day()) -> [InvestmentHoldingHistoryPoint] {
        guard let account = account(accountID), let asset = asset(assetID),
              let firstDay = account.events.filter({ $0.assetID == assetID }).map(\.day).min() else { return [] }
        // Replay this account only: another account's incomplete records must not hide this holding.
        var scoped = self
        scoped.accounts = [account]
        var points: [InvestmentHoldingHistoryPoint] = []
        var segment = 0
        scoped.visitDailyLedgers(on: dates.filter { $0 >= firstDay && $0 <= today && ($0 < Self.day() || dailySnapshots?.accountValues?[accountID]?[account.snapshotDay(on: $0)]?.holdings != nil) }) { day, ledgers in
            guard let position = ledgers[0].positions[assetID],
                  let value = asset.historyUsesInvestment
                    ? Optional(position.netCost - position.realized)
                    : (asset.historyUsesAmount
                        ? (day >= Self.day() ? scoped.closingValuationBook(on: day) : scoped)
                            .positionValue(position, asset: asset, on: day, requiresDailyPrices: true)
                        : Optional(position.quantity)) else {
                segment += 1
                return
            }
            points.append(.init(day: day, value: value, segment: segment))
        }
        return points
    }
}

extension InvestmentAsset {
    var historyUsesInvestment: Bool { kind == .fund || kind == .wealth }
    var historyUsesAmount: Bool { historyUsesInvestment || kind.usesBalance || kind == .insurance }
    var historyUnit: String { kind == .crypto ? code : kind.unit }
}
