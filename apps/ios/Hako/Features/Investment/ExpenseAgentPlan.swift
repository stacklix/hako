import Foundation

/// Owned by one agent run. Tool batches execute serially, so queries and
/// previews can share the same monthly snapshot without a persistent cache.
@MainActor
final class ExpenseAgentTurn {
    private let fetch: @MainActor (String) async throws -> ExpenseMonth
    private var months: [String: ExpenseMonth] = [:]

    init(fetch: @escaping @MainActor (String) async throws -> ExpenseMonth) {
        self.fetch = fetch
    }

    func loadDirectory(for date: Date) async throws {
        if months.isEmpty { _ = try await month(ExpenseMonth.key(date)) }
    }

    func directory() throws -> String? {
        guard let data = months.values.first else { return nil }
        return try InvestmentAgentTools.json(ExpenseAgentPlan.directory(data))
    }

    func month(_ key: String) async throws -> ExpenseMonth {
        try Task.checkCancellation()
        if let cached = months[key] { return cached }
        let data = try await fetch(key)
        try Task.checkCancellation()
        // Categories, tags and the expense revision are shared across months.
        if let existing = months.values.first, existing.revision != data.revision {
            months.removeAll()
        }
        months[key] = data
        return data
    }

    func prepare(_ inputs: [ExpenseAgentPlan.Input], revision: Int64?, now: Date) async throws
        -> (ExpenseAgentPlan, [InvestmentAgentProposal.Change]) {
        let keys = try ExpenseAgentPlan.months(inputs, today: ExpenseMonth.dateKey(now))
        var snapshots: [String: ExpenseMonth] = [:]
        var expected = revision
        for key in keys {
            let data = try await month(key)
            if let expected, data.revision != expected {
                throw InvestmentError.invalid("支出已变化，请使用最新支出目录重新生成预览。")
            }
            expected = data.revision
            snapshots[key] = data
        }
        guard let version = expected else { throw InvestmentError.invalid("缺少支出版本，请重新核对。") }
        return try ExpenseAgentPlan.prepare(inputs, revision: version, months: snapshots, now: now)
    }
}

/// The model describes intent. Only the app assigns IDs, resolves labels and
/// translates validated, user-visible entries into a revision-checked batch.
struct ExpenseAgentPlan: Codable {
    enum Operation: String, Codable { case add, edit, delete }
    struct Input: Codable {
        let operation: Operation
        var id: String?
        var month: String?
        var day: String?
        var clock: String?
        var amount: String?
        var category: String?
        var tags: [String]?
        var note: String?
    }
    struct Mutation: Codable {
        let operation: Operation
        let id: String
        let entry: ExpenseEntry?
    }
    let revision: Int64
    let inputs: [Input]
    let changes: [Mutation]
    let createTags: [ExpenseLabel]
    let responseMonth: String

    static var tool: LanguageModelTool {
        let fields: [String: [String: Any]] = [
            "operation": ["type": "string", "enum": ["add", "edit", "delete"]],
            "id": ["type": "string", "description": "修改或删除时使用查询结果中的支出 ID"],
            "month": ["type": "string", "description": "修改或删除前的记录月份 YYYY-MM"],
            "day": ["type": "string", "description": "日期 YYYY-MM-DD，新增必填"],
            "clock": ["type": "string", "description": "北京时间 HH:mm:ss，可省略"],
            "amount": ["type": "string", "description": "人民币元，正数，最多两位小数，新增必填"],
            "category": ["type": "string", "description": "已有一级分类名称或未分类"],
            "tags": ["type": "array", "items": ["type": "string"], "maxItems": 128,
                     "description": "完整标签名称数组。自动复用或新建，空数组清空"],
            "note": ["type": "string", "description": "备注，最多240个字符"]
        ]
        return LanguageModelTool(name: "propose_expenses",
            description: "生成支出草稿，可合并多笔。新增用当前支出目录直接 add，应用自动查重。修改或删除先查原记录，edit 只传改动字段，delete 只传 operation、month、id。不会直接写入。",
            properties: [
                "revision": ["type": "string", "description": "本轮支出目录中的 revision"],
                "changes": ["type": "array", "minItems": 1, "maxItems": 50,
                            "items": ["type": "object", "properties": fields, "required": ["operation"], "additionalProperties": false]]
            ], required: ["revision", "changes"])
    }

    static func validMonth(_ value: String) -> Bool {
        validDate(value + "-01")
    }

    private static func validDate(_ value: String) -> Bool {
        let f = InvestmentBook.snapshotDateFormatter()
        guard value.count == 10, value >= "1900-01-01", let date = f.date(from: value) else { return false }
        return ExpenseMonth.dateKey(date) == value
    }

    static func directory(_ data: ExpenseMonth) -> [String: Any] {
        ["revision": String(data.revision), "categories": data.categories.map(\.name), "tags": data.tags.map(\.name)]
    }

    static func query(_ args: [String: Any], data: ExpenseMonth) throws -> [String: Any] {
        guard args["month"] as? String == data.month, validMonth(data.month),
              args.keys.allSatisfy({ InvestmentAgentHarness.readExpenses.properties[$0] != nil }) else {
            throw InvestmentError.invalid("请提供有效的支出查询月份和筛选条件。")
        }
        func text(_ key: String) throws -> String? {
            guard let v = args[key] else { return nil }
            guard let s = v as? String, !s.isEmpty else { throw InvestmentError.invalid("请核对查询条件 " + key) }
            return s
        }
        let day = try text("day"), category = try text("category"), tag = try text("tag"), query = try text("query")
        if let day, !validDate(day) || !day.hasPrefix(data.month + "-") { throw InvestmentError.invalid("请核对月份和日期。") }
        let offset = args["offset"] as? Int ?? 0, limit = args["limit"] as? Int ?? 20
        guard offset >= 0, (0...40).contains(limit) else { throw InvestmentError.invalid("请核对支出查询分页范围。") }
        let tags = Dictionary(uniqueKeysWithValues: data.tags.map { ($0.id, $0.name) })
        let entries = data.entries.filter { e in
            if let day, day != e.day { return false }
            if let category, data.category(e.categoryID).name != category { return false }
            if let tag, !e.tagIDs.contains(where: { tags[$0] == tag }) { return false }
            if let query, !e.note.localizedCaseInsensitiveContains(query) { return false }
            return true
        }
        let rows: [[String: Any]] = entries.dropFirst(offset).prefix(limit).map { e in
            ["id": e.id, "day": e.day, "clock": e.clock, "amount": yuan(e.cents), "category": data.category(e.categoryID).name,
             "tags": e.tagIDs.compactMap { tags[$0] }, "note": e.note]
        }
        var result = directory(data)
        result["month"] = data.month
        result["currency"] = "CNY"
        result["rows"] = rows
        result["total"] = entries.count
        result["amount"] = yuan(entries.reduce(0) { $0 + $1.cents })
        if limit > 0 && offset < entries.count - rows.count { result["next_offset"] = offset + rows.count }
        return result
    }

    private static func yuan(_ cents: Int) -> String { "\(cents / 100)." + String(format: "%02d", cents % 100) }

    static func parse(_ args: [String: Any]) throws -> (Int64, [Input]) {
        guard let raw = args["revision"] as? String, let revision = Int64(raw), revision >= 0,
              let rows = args["changes"] as? [[String: Any]], (1...50).contains(rows.count) else {
            throw InvestmentError.invalid("请使用本轮支出目录的版本号，一次预览 1 至 50 笔。")
        }
        let allowed: Set<String> = ["operation","id","month","day","clock","category","tags","note","amount"]
        guard rows.allSatisfy({ Set($0.keys).isSubset(of: allowed) && !$0.values.contains(where: { $0 is NSNull }) }),
              let inputs = try? JSONDecoder().decode([Input].self, from: JSONSerialization.data(withJSONObject: rows)) else {
            throw InvestmentError.invalid("请核对支出字段，金额使用十进制字符串，标签使用名称数组。")
        }
        return (revision, inputs)
    }

    static func months(_ inputs: [Input], today: String) throws -> [String] {
        guard (1...50).contains(inputs.count) else { throw InvestmentError.invalid("请提供 1 至 50 笔支出。") }
        var months = Set<String>()
        for input in inputs {
            if input.operation == .add {
                guard input.id == nil, input.month == nil, input.day != nil, input.amount != nil else {
                    throw InvestmentError.invalid("新增支出需要日期和金额，不能指定记录 ID 或原月份。")
                }
            } else {
                guard let month = input.month, validMonth(month), input.id?.isEmpty == false else {
                    throw InvestmentError.invalid("请先查询目标支出的原月份和记录 ID。")
                }
                months.insert(month)
            }
            if let day = input.day {
                guard validDate(day), day <= today else { throw InvestmentError.invalid("支出日期无效或晚于今天。") }
                months.insert(String(day.prefix(7)))
            }
        }
        return months.sorted()
    }

    static func prepare(_ inputs: [Input], revision: Int64, months: [String: ExpenseMonth], now: Date) throws
        -> (ExpenseAgentPlan, [InvestmentAgentProposal.Change]) {
        typealias Change = InvestmentAgentProposal.Change
        let keys = try self.months(inputs, today: ExpenseMonth.dateKey(now))
        guard let key = keys.first, let catalog = months[key],
              keys.allSatisfy({ months[$0]?.revision == revision && months[$0]?.month == $0 }) else {
            throw InvestmentError.invalid("支出已变化，请重新查询后再生成预览。")
        }
        var changes: [Mutation] = [], preview: [Change] = [], created: [ExpenseLabel] = []
        var seen = Set<String>()
        var responseMonth = key
        for input in inputs {
            let old = input.month.flatMap { months[$0] }?.entries.first { $0.id == input.id }
            guard input.operation == .add || old != nil else { throw InvestmentError.invalid("找不到这笔支出，请重新查询。") }
            let id = old?.id ?? UUID().uuidString
            guard seen.insert(id).inserted else { throw InvestmentError.invalid("同一笔支出只能修改或删除一次。") }
            var next: ExpenseEntry?
            var extra: [Change.Field] = []
            if input.operation == .delete {
                guard input.day == nil, input.amount == nil, input.clock == nil, input.tags == nil,
                      input.category == nil, input.note == nil else { throw InvestmentError.invalid("删除时只需提供原月份和支出 ID。") }
            } else {
                var entry = old ?? ExpenseEntry(id: id, day: "", clock: ExpenseMonth.clock(now), cents: 0, categoryID: "", tagIDs: [], note: "")
                if let day = input.day { entry.day = day }
                if let clock = input.clock {
                    guard clock.range(of: #"^(?:[01][0-9]|2[0-3]):[0-5][0-9]:[0-5][0-9]$"#, options: .regularExpression) != nil,
                          clock.utf8.count == 8 else { throw InvestmentError.invalid("请提供 HH:mm:ss 格式的支出时间。") }
                    entry.clock = clock
                }
                if let amount = input.amount {
                    guard let cents = ExpenseEntry.parseAmount(amount) else { throw InvestmentError.invalid("支出金额必须为正数，最多 7 位整数和 2 位小数。") }
                    entry.cents = cents
                }
                if let note = input.note {
                    guard note.unicodeScalars.count <= 240, !note.contains("\0") else { throw InvestmentError.invalid("请核对支出备注，最多 240 个字符。") }
                    entry.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let name = input.category {
                    guard let label = (catalog.categories + [.unassigned]).first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame })
                    else { throw InvestmentError.invalid("分类不存在，请使用查询到的一级分类或未分类。") }
                    entry.categoryID = label.id
                }
                if let names = input.tags {
                    guard names.count <= 128 else { throw InvestmentError.invalid("每笔支出最多 128 个标签。") }
                    entry.tagIDs = []
                    for raw in names {
                        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !name.isEmpty, name.unicodeScalars.count <= 16, !name.contains(where: \.isNewline), !name.contains("\0") else {
                            throw InvestmentError.invalid("标签名称请使用 1 至 16 个字符且不能换行。")
                        }
                        let label: ExpenseLabel
                        if let existing = (catalog.tags + created).first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
                            label = existing
                        } else {
                            guard created.count < 128 else { throw InvestmentError.invalid("本批新标签过多。") }
                            label = ExpenseLabel(name: name, color: .teal, icon: "tag")
                            created.append(label)
                        }
                        if !entry.tagIDs.contains(label.id) { entry.tagIDs.append(label.id) }
                    }
                }
                guard old != entry else { throw InvestmentError.invalid("该笔支出没有变化。") }
                responseMonth = String(entry.day.prefix(7))
                if input.operation == .add {
                    let same = { (row: ExpenseEntry) in row.day == entry.day && row.cents == entry.cents }
                    if months[responseMonth]?.entries.contains(where: same) == true || changes.compactMap(\.entry).contains(where: same) {
                        extra.append(.init(id: "duplicate", label: "可能重复", before: nil, after: "当天已有同金额支出，请核对后再确认。"))
                    }
                }
                next = entry
            }
            func names(_ e: ExpenseEntry) -> String {
                let values = e.tagIDs.compactMap { tag in (catalog.tags + created).first { $0.id == tag }?.name }
                return values.isEmpty ? "无" : values.joined(separator: "、")
            }
            func field(_ id: String, _ label: String, _ value: (ExpenseEntry) -> String) -> Change.Field {
                .init(id: id, label: label, before: old.map(value), after: next.map(value))
            }
            let newNames = created.filter { next?.tagIDs.contains($0.id) == true }.map(\.name)
            if !newNames.isEmpty {
                extra.append(.init(id: "new_tags", label: "将新建标签", before: nil, after: newNames.joined(separator: "、")))
            }
            let fields = [
                field("amount", "金额") { ExpenseEntry.amount($0.cents) },
                field("day", "日期") { $0.day }, field("clock", "时间") { $0.clock },
                field("category", "分类") { catalog.category($0.categoryID).name },
                field("tags", "标签", names), field("note", "备注") { $0.note.isEmpty ? "无" : $0.note }
            ] + extra
            let op: Change.Operation = input.operation == .add ? .add : (input.operation == .edit ? .edit : .remove)
            preview.append(Change(id: id, operation: op, title: catalog.category(next?.categoryID ?? old?.categoryID ?? "").name, fields: fields))
            changes.append(.init(operation: input.operation, id: id, entry: next))
        }
        // Summarize each affected budget once, using the complete batch, not intermediate balances.
        let additions = Dictionary(grouping: changes.compactMap(\.entry)) { String($0.day.prefix(7)) }
        var shown = Set<String>()
        for (index, change) in changes.enumerated() {
            guard let entry = change.entry else { continue }
            let key = String(entry.day.prefix(7))
            guard let month = months[key], month.budget?.configured == true, let added = additions[key] else { continue }
            var row = preview[index]
            var fields = row.fields
            for category in [entry.categoryID, nil] {
                guard shown.insert(key + "/" + (category ?? "") + (category == nil ? "/total" : "")).inserted else { continue }
                let cents = added.reduce(0) { $0 + (category == nil || $1.categoryID == category ? $1.cents : 0) }
                guard let usage = month.projectedUsage(category: category, replacing: seen, adding: cents) else { continue }
                let name = category.map { catalog.category($0).name } ?? "月"
                fields.append(.init(id: category == nil ? "month_budget" : "category_budget",
                                    label: name + "预算", before: nil, after: "本批记账后" + usage.status))
            }
            row.fields = fields
            preview[index] = row
        }
        return (Self(revision: revision, inputs: inputs, changes: changes, createTags: created, responseMonth: responseMonth), preview)
    }

    func payload() throws -> [String: Any] {
        ["action": "applyEntries", "revision": revision,
         "createTags": try JSONSerialization.jsonObject(with: JSONEncoder().encode(createTags)),
         "changes": try JSONSerialization.jsonObject(with: JSONEncoder().encode(changes))]
    }
}
