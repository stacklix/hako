import Foundation

struct ExpenseColor: Codable, Hashable {
    let rgb: UInt32

    init(_ rgb: UInt32) {
        precondition(rgb <= 0xFFFFFF)
        self.rgb = rgb
    }

    var hex: String { String(format: "#%06X", rgb) }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard value.utf8.count == 7, value.first == "#", value.dropFirst().allSatisfy(\.isHexDigit),
              let rgb = UInt32(value.dropFirst(), radix: 16) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "颜色应为 #RRGGBB")
        }
        self.init(rgb)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hex)
    }

    static let orange = ExpenseColor(0xFF9500)
    static let blue = ExpenseColor(0x007AFF)
    static let purple = ExpenseColor(0xAF52DE)
    static let brown = ExpenseColor(0xA2845E)
    static let teal = ExpenseColor(0x30B0C7)
    static let pink = ExpenseColor(0xFF2D55)
    static let red = ExpenseColor(0xFF3B30)
    static let gray = ExpenseColor(0x8E8E93)
    static let indigo = ExpenseColor(0x5856D6)
    static let cyan = ExpenseColor(0x32ADE6)
}

struct ExpenseLabel: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var name: String
    var color: ExpenseColor
    var icon: String
    var count = 0

    static let unassigned = ExpenseLabel(id: "", name: "未分类", color: .gray, icon: "other")
    static let untagged = ExpenseLabel(id: "", name: "无标签", color: .gray, icon: "tag")
    var isTag: Bool { icon == "tag" }

    fileprivate static let defaultCategories: [(name: String, icon: String, color: ExpenseColor)] = [
        ("日常餐饮", "meal", .orange), ("日常交通", "transit", .blue),
        ("居家生活", "household", .teal), ("住房物业", "housing", .brown),
        ("车辆支出", "vehicle", .indigo), ("个人购物", "shopping", .purple),
        ("子女养育", "child", .pink), ("医疗健康", "health", .red),
        ("教育培训", "study", .blue), ("软件服务", "software", .indigo),
        ("休闲娱乐", "game", .purple), ("旅行度假", "vacation", .cyan),
        ("探亲返乡", "homecoming", .teal), ("人情往来", "gift", .red),
        ("工作支出", "work", .brown), ("其他支出", "parcel", .gray)
    ]
}

struct ExpenseEntry: Identifiable, Codable, Equatable {
    var id = UUID().uuidString
    var day: String
    var clock: String
    var cents: Int
    var categoryID: String
    var tagIDs: [String]
    var note: String

    static func parseAmount(_ input: String) -> Int? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: #"^[0-9]{1,7}(\.[0-9]{0,2})?$"#, options: .regularExpression) != nil,
              let amount = Decimal(string: value, locale: Locale(identifier: "en_US_POSIX")), amount > 0 else { return nil }
        return NSDecimalNumber(decimal: amount * 100).intValue
    }

    static func amount(_ cents: Int) -> String {
        let yuan = (cents / 100).formatted(.number.locale(Locale(identifier: "zh_CN")))
        return "¥" + yuan + String(format: ".%02d", cents % 100)
    }
}

struct ExpenseBudget: Codable, Equatable {
    var total = 0
    var categories: [String: Int] = [:]
    var autoRepeat = true

    var configured: Bool { total > 0 || !categories.isEmpty }
    var allocated: Int { categories.values.reduce(0, +) }
}

struct ExpenseBudgetUsage: Equatable {
    let limit: Int
    let spent: Int

    init?(_ limit: Int?, spent: Int) {
        guard let limit, limit > 0 else { return nil }
        self.limit = limit
        self.spent = spent
    }

    var ratio: Double { Double(spent) / Double(limit) }
    var remaining: Int { limit - spent }
    var over: Bool { spent > limit }
    var status: String {
        if remaining == 0 { return "已用完" }
        return (over ? "超支 " : "剩余 ") + ExpenseEntry.amount(abs(remaining))
    }
}

struct ExpenseMonth: Decodable {
    let month: String
    let revision: Int64
    let categories: [ExpenseLabel]
    let tags: [ExpenseLabel]
    let entries: [ExpenseEntry]
    var budget: ExpenseBudget?
    var budgetSource: String?

    var monthTitle: String { String(month.prefix(4)) + "年" + String(month.suffix(2)) + "月" }
    var monthlyUsage: ExpenseBudgetUsage? { ExpenseBudgetUsage(budget?.total, spent: total) }

    func categoryUsage(for section: Section) -> ExpenseBudgetUsage? {
        ExpenseBudgetUsage(budget?.categories[section.id], spent: section.total)
    }

    static func nextKey(_ now: Date = .now) -> String {
        key(InvestmentBook.calendar.date(byAdding: .month, value: 1, to: now)!)
    }

    func dailyAllowance(now: Date = .now) -> Int? {
        let calendar = InvestmentBook.calendar
        guard let usage = monthlyUsage, month >= Self.key(now),
              let first = InvestmentBook.snapshotDateFormatter().date(from: month + "-01"),
              let days = calendar.range(of: .day, in: .month, for: first) else { return nil }
        let elapsed = month == Self.key(now) ? calendar.component(.day, from: now) - 1 : 0
        return max(0, usage.remaining) / (days.count - elapsed)
    }

    // Deduct replaced entries before applying the new amounts, also for category and month moves.
    func projectedUsage(category: String?, replacing ids: Set<String>, adding cents: Int) -> ExpenseBudgetUsage? {
        guard let budget else { return nil }
        let limit = category.map { budget.categories[$0] ?? 0 } ?? budget.total
        guard limit > 0 else { return nil }
        let spent = entries.reduce(cents) { result, entry in
            guard !ids.contains(entry.id), category == nil || category == entry.categoryID else { return result }
            return result + entry.cents
        }
        return ExpenseBudgetUsage(limit, spent: spent)
    }

    func initialCategories() -> [ExpenseLabel]? {
        // Creating categories and then deleting them requires at least two writes.
        // An empty ledger can already have revision 1 after server-side cleanup.
        guard categories.isEmpty, tags.isEmpty, entries.isEmpty, (0...1).contains(revision) else { return nil }
        return ExpenseLabel.defaultCategories.map {
            ExpenseLabel(name: $0.name, color: $0.color, icon: $0.icon)
        }
    }

    enum DetailScope: Hashable {
        case all, category(String), tag(String)
    }

    // The same date can appear in different lists within the same lazy stack.
    struct DayID: Hashable {
        let scope: DetailScope
        let date: String
    }

    typealias Section = Group<String>
    typealias Day = Group<DayID>

    struct Group<Key: Hashable>: Identifiable {
        let id: Key
        let items: [ExpenseEntry]
        let total: Int

        init(id: Key, items: [ExpenseEntry]) {
            self.id = id
            self.items = items
            total = items.reduce(0) { $0 + $1.cents }
        }
    }

    static func dateKey(_ date: Date) -> String {
        let c = InvestmentBook.calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
    }

    static func key(_ date: Date = .now) -> String { String(dateKey(date).prefix(7)) }

    static func clock(_ date: Date = .now) -> String {
        let c = InvestmentBook.calendar.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02d", c.hour!, c.minute!, c.second!)
    }

    var total: Int { entries.reduce(0) { $0 + $1.cents } }

    func dailyAverage(now: Date = .now) -> Int {
        let calendar = InvestmentBook.calendar
        guard let first = InvestmentBook.snapshotDateFormatter().date(from: month + "-01"),
              let range = calendar.range(of: .day, in: .month, for: first) else { return 0 }
        let count = month == Self.key(now) ? calendar.component(.day, from: now) : range.count
        return (total + count / 2) / count
    }

    func category(_ id: String) -> ExpenseLabel {
        categories.first { $0.id == id } ?? .unassigned
    }

    static func days(for rows: [ExpenseEntry], scope: DetailScope) -> [Day] {
        Dictionary(grouping: rows, by: \.day)
            .map { Day(id: DayID(scope: scope, date: $0.key), items: $0.value) }
            .sorted { $0.id.date > $1.id.date }
    }

    var breakdown: [Section] {
        var groups = Dictionary(grouping: entries, by: \.categoryID)
        for category in categories where budget?.categories[category.id] != nil && groups[category.id] == nil {
            groups[category.id] = []
        }
        return Self.ranked(groups)
    }

    var tagBreakdown: [Section] {
        var groups: [String: [ExpenseEntry]] = [:]
        for entry in entries {
            if entry.tagIDs.isEmpty {
                groups[ExpenseLabel.untagged.id, default: []].append(entry)
            } else {
                for id in Set(entry.tagIDs) {
                    groups[id, default: []].append(entry)
                }
            }
        }
        return Self.ranked(groups)
    }

    private static func ranked(_ groups: [String: [ExpenseEntry]]) -> [Section] {
        groups.map { Section(id: $0.key, items: $0.value) }
            .sorted { $0.total == $1.total ? $0.id < $1.id : $0.total > $1.total }
    }
}

enum ExpenseChange {
    case save(ExpenseEntry), delete(String)
    case saveBudget(ExpenseBudget)
    case addCategories([ExpenseLabel])
    case saveLabel(ExpenseLabel), removeLabel(ExpenseLabel, target: String)

    func payload(revision: Int64) throws -> [String: Any] {
        var body: [String: Any] = ["revision": revision]
        switch self {
        case .saveBudget(let budget):
            body["action"] = "saveBudget"
            body["budget"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(budget))
        case .addCategories(let categories):
            body["action"] = "addCategories"
            body["categories"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(categories))
        case .save(let entry):
            body["action"] = "saveEntry"
            body["entry"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(entry))
        case .delete(let id):
            body["action"] = "deleteEntry"
            body["id"] = id
        case .saveLabel(let label):
            body["action"] = label.isTag ? "saveTag" : "saveCategory"
            body["label"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(label))
        case .removeLabel(let label, let target):
            body["action"] = label.isTag ? "deleteTag" : "deleteCategory"
            body["id"] = label.id
            body["target"] = target
        }
        return body
    }
}
