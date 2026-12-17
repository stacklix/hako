import SwiftUI

struct NotebookEditor: View {
    @ObservedObject var store: NotebookStore
    let page: NotebookPage?
    var inserted: ((UUID) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var value: NotebookText
    @State private var selection: TextSelection?
    @State private var error: String?
    @State private var settings = false
    @FocusState private var focus: Field?
    private enum Field { case title, body }

    init(store: NotebookStore, page: NotebookPage?, inserted: ((UUID) -> Void)? = nil) {
        self.store = store
        self.page = page
        self.inserted = inserted
        _value = State(initialValue: page?.content ?? NotebookText(title: "", body: ""))
    }

    private var changed: Bool { value != (page?.content ?? NotebookText(title: "", body: "")) }

    private var location: String {
        guard let item = try? NotebookLibrary.load().active else { return "无法读取笔记本配置" }
        return item.name + " · " + item.location(store.scope.repository)
    }

    var body: some View {
        SettingsSheet(title: page == nil ? "新建笔记" : "编辑笔记", hasChanges: changed,
                      saveEnabled: changed && value.valid, onSave: save, saveAccessibilityLabel: "保存笔记") {
            VStack(alignment: .leading, spacing: 0) {
                Button { settings = true } label: {
                    HStack {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                        Text(location).lineLimit(2).truncationMode(.middle)
                        Image(systemName: "chevron.right")
                    }.font(.footnote).foregroundStyle(.secondary).padding(.top, 10).padding(.horizontal, 20)
                }.accessibilityLabel("GitHub 仓库和保存位置").accessibilityValue(location)
                VStack(alignment: .leading, spacing: 6) {
                    Text("标题").font(.subheadline).foregroundStyle(.secondary)
                    TextField("笔记标题", text: $value.title)
                        .accessibilityLabel("标题").font(.title3.bold()).focused($focus, equals: .title)
                        .submitLabel(.next).onSubmit { focus = .body }
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .contentShape(Rectangle()).hakoFormInputFocusRegion(enabled: true)
                    .simultaneousGesture(TapGesture().onEnded { focus = .title })
                Divider().padding(.horizontal, 20)
                VStack(alignment: .leading, spacing: 6) {
                    Text("正文 · Markdown").font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 5)
                    TextEditor(text: $value.body, selection: $selection).focused($focus, equals: .body)
                        .accessibilityLabel("正文").scrollContentBackground(.hidden)
                        .scrollDismissesKeyboard(.interactively)
                        .overlay(alignment: .topLeading) {
                            if value.body.isEmpty {
                                Text("从这里开始写，支持 Markdown…").foregroundStyle(.tertiary)
                                    .padding(.horizontal, 5).padding(.top, 8).allowsHitTesting(false)
                            }
                        }
                }.padding(.horizontal, 15).padding(.vertical, 12)
                    .contentShape(Rectangle()).hakoFormInputFocusRegion(enabled: true)
                    .simultaneousGesture(TapGesture().onEnded { focus = .body })
                if let error { Text(error).font(.footnote).foregroundStyle(.red).padding() }
                Divider()
                HStack(spacing: 0) {
                    ForEach(NotebookFormat.allCases, id: \.self) { kind in
                        Button { format(kind) } label: {
                            Group {
                                switch kind {
                                case .heading: Text("H₂").bold()
                                case .bold: Image(systemName: "bold")
                                case .bullet: Image(systemName: "list.bullet")
                                case .task: Image(systemName: "checklist")
                                case .quote: Image(systemName: "text.quote")
                                }
                            }.frame(width: 44, height: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain).accessibilityLabel(kind.rawValue)
                    }
                    Spacer()
                    Text("\(value.body.filter { !$0.isWhitespace }.count) 字")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }.padding(.horizontal, 12)
            }
            .background(HakoStyle.card)
            .onKeyPress(keys: ["s"], phases: .down) { key in
                guard key.modifiers.contains(.command) else { return .ignored }
                if changed && value.valid { save() }
                return .handled
            }
            .onAppear { focus = page == nil ? .title : .body }
            .sheet(isPresented: $settings) {
                NotebookSettings(store: store, lockLocation: changed || page != nil)
            }
        }
    }

    private func format(_ kind: NotebookFormat) {
        let range: Range<String.Index>
        if let selection, case .selection(let selected) = selection.indices { range = selected }
        else { range = value.body.endIndex..<value.body.endIndex }
        let next = kind.apply(to: &value.body, selection: range)
        selection = TextSelection(range: next)
        focus = .body
    }

    private func save() {
        var text = value
        text.title = text.title.notebookTrimmed
        let id = page?.id ?? UUID()
        if store.save(sync: true, { book in
            try book.write(id, revision: page?.revision, text: text, source: .manual)
        }) {
            dismiss()
            if page == nil { inserted?(id) }
        } else {
            error = store.error
            store.error = nil
        }
    }
}

enum NotebookTaskTarget {
    case simple(NotebookTodo?)
    case note(NotebookPage, NotebookTaskItem?)

    var title: String? {
        switch self {
        case .simple(let todo): todo?.title
        case .note(_, let item): item?.title
        }
    }

    var day: String? {
        if case .simple(let todo) = self { return todo?.day }
        return nil
    }

    var done: Bool {
        switch self {
        case .simple(let todo): todo?.done ?? false
        case .note(_, let item): item?.done ?? false
        }
    }

    func save(in book: inout NotebookBook, title: String?, day: String, done: Bool) throws {
        switch self {
        case .simple(let original):
            let value = title.map { NotebookTodo(id: original?.id ?? UUID(), day: day, title: $0, done: done) }
            try book.todos.replace(original, with: value)
        case .note(let page, let item):
            if let item { try book.changeTask(item, in: page, title: title, done: done) }
            else if let title { try book.addTask(title, to: page) }
        }
    }
}

struct NotebookTaskEditor: View {
    @ObservedObject var store: NotebookStore
    let target: NotebookTaskTarget
    private let initialDay: String
    @State private var date: Date
    @State private var text: String
    @State private var error: String?
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss

    init(store: NotebookStore, target: NotebookTaskTarget = .simple(nil)) {
        self.store = store
        self.target = target
        let date = target.day.flatMap(NotebookDay.date) ?? .now
        initialDay = NotebookDay.key(date)
        _date = State(initialValue: date)
        _text = State(initialValue: target.title ?? "")
    }

    var body: some View {
        let editing = target.title != nil
        let changed = text != (target.title ?? "") || initialDay != NotebookDay.key(date)
        let valid = changed && !text.notebookTrimmed.isEmpty && !text.contains(where: \.isNewline)
        SettingsSheet(title: editing ? "编辑待办" : "新增待办", hasChanges: changed,
                      saveEnabled: valid, onSave: { save(text.notebookTrimmed) },
                      saveAccessibilityLabel: editing ? "保存待办" : "添加待办") {
            Form {
                Section {
                    HakoFormTextInput(title: "待办内容", placeholder: "要做什么？", text: $text, lineLimit: 1...1)
                    if case .simple = target {
                        DatePicker("日期", selection: $date, displayedComponents: .date).hakoFormRow()
                    }
                } header: {
                    if case .note(let page, _) = target { Text(page.content?.title ?? "") }
                }
                if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
                if editing {
                    Button("删除待办", role: .destructive) { deleting = true }.hakoFormRow()
                }
            }
            .hakoDeleteConfirmation(Text("删除这项待办？"), isPresented: $deleting,
                                    message: target.title.map { Text(verbatim: $0) }) { save(nil) }
        }
    }

    private func save(_ title: String?) {
        if store.save(sync: true, { try target.save(in: &$0, title: title, day: NotebookDay.key(date), done: target.done) }) {
            dismiss()
        } else { error = store.error; store.error = nil }
    }
}

struct NotebookDifferenceView: View {
    let before: NotebookText?
    let after: NotebookText?

    var body: some View {
        let rows = NotebookDifference.rows(before, after)
        VStack(alignment: .leading, spacing: 10) {
            ForEach(rows.indices, id: \.self) { index in
                let row = rows[index]
                VStack(alignment: .leading, spacing: 3) {
                    Text(row.label).font(.caption).foregroundStyle(.secondary)
                    if !row.old.isEmpty {
                        Text(verbatim: row.old).strikethrough().foregroundStyle(.secondary)
                            .accessibilityLabel("修改前 " + row.old)
                    }
                    Text(verbatim: row.new.isEmpty ? "已移除" : row.new).fontWeight(.medium)
                        .accessibilityLabel("修改后 " + (row.new.isEmpty ? "已移除" : row.new))
                }
            }
        }.font(.subheadline).textSelection(.enabled)
    }
}
