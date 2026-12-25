import Foundation

/// A local calendar day, independent of the time zone used when reopening the notebook.
enum NotebookDay {
    static func display(_ date: Date, today: Date) -> String {
        Calendar.current.isDate(date, equalTo: today, toGranularity: .year)
            ? date.formatted(.dateTime.month().day()) : date.formatted(.dateTime.year().month().day())
    }

    static func key(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    static func date(_ key: String) -> Date? {
        let parts = key.split(separator: "-")
        guard key.utf8.count == 10, parts.count == 3, let year = Int(parts[0]), (1...9999).contains(year),
              let month = Int(parts[1]), (1...12).contains(month), let day = Int(parts[2]), (1...31).contains(day),
              let value = Calendar(identifier: .gregorian).date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              Self.key(value) == key else { return nil }
        return value
    }
}

struct NotebookTodoChange: Codable, Equatable {
    let before: NotebookTodo?
    let after: NotebookTodo

    var summary: String { (before == nil ? "新增待办" : "完成待办") + " · " + after.day + "\n" + after.title }
}

extension NotebookBook {
    mutating func applyTodo(_ change: NotebookTodoChange, message id: UUID, confirm: Bool) throws {
        guard let i = messages.firstIndex(where: { $0.id == id }), messages[i].mode == .automatic,
              messages[i].pending || (!confirm && messages[i].todoProposal == change),
              change.after.valid else { throw NotebookTodos.stale }
        if let original = change.before {
            guard todos.items.contains(original), !original.done, change.after.done,
                  original.id == change.after.id, original.title == change.after.title,
                  original.day == change.after.day else { throw NotebookTodos.stale }
        } else if todos.items.contains(where: { $0.day == change.after.day && $0.title == change.after.title && !$0.done }) {
            messages[i].todoProposal = nil
            messages[i].reply = "这项待办已在清单中。"
            return
        }
        if confirm {
            messages[i].todoProposal = change
        } else {
            try todos.replace(change.before, with: change.after)
            messages[i].reply = "已" + change.summary
            messages[i].todoReceipt = change
            messages[i].todoProposal = nil
        }
    }

    mutating func undoTodo(_ id: UUID) throws {
        guard let i = messages.firstIndex(where: { $0.id == id }), let change = messages[i].todoReceipt else {
            throw NotebookTodos.stale
        }
        try todos.replace(change.after, with: change.before)
        messages[i].todoReceipt = nil
        messages[i].reply = "已撤销 · " + change.summary
    }
}

struct NotebookTodo: Codable, Equatable, Identifiable {
    var id = UUID()
    var day: String
    var title: String
    var done = false

    var year: String { String(day.prefix(4)) }
    var line: String { (done ? "- [x] " : "- [ ] ") + title }
    var valid: Bool {
        NotebookDay.date(day) != nil && !title.notebookTrimmed.isEmpty && !title.contains(where: \.isNewline)
    }
}

struct NotebookTodos: Codable, Equatable {
    private(set) var items: [NotebookTodo] = []
    // Canonical Markdown at the last successful sync. Local UUIDs never go into Git.
    var synced: [String: String] = [:]

    var years: Set<String> { Set(items.map(\.year)).union(synced.keys) }
    var dirtyYears: Set<String> { years.filter { markdown($0) != synced[$0] } }

    mutating func replace(_ original: NotebookTodo?, with value: NotebookTodo?) throws {
        if let value, !value.valid { throw HakoError(message: "请填写单行待办内容和有效日期。") }
        if let original {
            guard let index = items.firstIndex(of: original), value == nil || value?.id == original.id else {
                throw Self.stale
            }
            if let value { items[index] = value } else { items.remove(at: index) }
        } else {
            guard let value, !items.contains(where: { $0.id == value.id }) else { throw Self.stale }
            items.append(value)
        }
        items.sort { $0.day > $1.day }
    }

    static var stale: HakoError { HakoError(message: "待办已有变化，请查看最新内容后重试。") }

    func markdown(_ year: String) -> String {
        var result = "# \(year) 年待办\n"
        var day = ""
        for item in items where item.year == year {
            if day != item.day {
                day = item.day
                result += "\n### \(day)\n\n"
            }
            result += item.line + "\n"
        }
        return result
    }

    static func parse(_ raw: String, year: String) throws -> [NotebookTodo] {
        let invalid = HakoError(message: "todos/\(year).md 格式有误，请检查年度标题、日期和待办行。未覆盖文件。")
        let lines = raw.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n")
        guard lines.first == "# \(year) 年待办" else { throw invalid }
        var day = ""
        var seen = Set<String>()
        var result = [NotebookTodo]()
        for line in lines.dropFirst() where !line.notebookTrimmed.isEmpty {
            if line.hasPrefix("### ") {
                day = String(line.dropFirst(4))
                guard day.hasPrefix(year + "-"), NotebookDay.date(day) != nil, seen.insert(day).inserted else { throw invalid }
            } else {
                guard !day.isEmpty, let task = NotebookTaskItem(index: 0, line: line),
                      !task.title.notebookTrimmed.isEmpty, !task.title.contains(where: \.isNewline) else { throw invalid }
                result.append(NotebookTodo(day: day, title: task.title, done: task.done))
            }
        }
        return result.sorted { $0.day > $1.day }
    }

    // Compare days against the common base. Independent edits and append-only changes
    // can be combined without guessing which of two identical lines was edited.
    mutating func merge(year: String, remote: [NotebookTodo], base: [NotebookTodo]) throws {
        let local = Dictionary(grouping: items.filter { $0.year == year }, by: \.day)
        let incoming = Dictionary(grouping: remote, by: \.day)
        let previous = Dictionary(grouping: base, by: \.day)
        var merged = [NotebookTodo]()
        for day in Set(local.keys).union(incoming.keys).union(previous.keys).sorted(by: >) {
            let here = local[day] ?? [], there = incoming[day] ?? []
            let old = (previous[day] ?? []).map(\.line)
            let a = here.map(\.line), b = there.map(\.line)
            if a == b || b == old { merged += here }
            else if a == old { merged += there }
            else if a.starts(with: old) && b.starts(with: old) {
                // A retry may see part of our own append already on the server.
                let shared = zip(a, b).prefix { $0 == $1 }.count
                merged += here + there.dropFirst(shared)
            } else if a.starts(with: old) && !there.isEmpty {
                merged += there + here.dropFirst(old.count)
            } else if b.starts(with: old) && !here.isEmpty {
                merged += here + there.dropFirst(old.count)
            } else {
                throw HakoError(message: "\(day) 的待办在本机和 GitHub 均有修改。请核对 todos/\(year).md 后重试，双方内容均已保留。")
            }
        }
        items.removeAll { $0.year == year }
        items += merged
        items.sort { $0.day > $1.day }
    }

    mutating func pull(year: String, raw: String?) throws {
        guard raw != synced[year] else { return }
        let incoming = try raw.map { try Self.parse($0, year: year) } ?? []
        let base = try synced[year].map { try Self.parse($0, year: year) } ?? []
        try merge(year: year, remote: incoming, base: base)
        synced[year] = raw == nil ? nil : Self(items: incoming).markdown(year)
    }

    // Rebase edits made while the network request was in flight.
    mutating func finishSync(from start: Self, result: Self) throws {
        if items == start.items { self = result; return }
        for year in start.years.union(result.years) where result.markdown(year) != start.markdown(year) {
            try merge(year: year, remote: result.items.filter { $0.year == year },
                      base: start.items.filter { $0.year == year })
        }
        synced = result.synced
    }
}
