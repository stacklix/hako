import SwiftUI

struct VLogsFilterButton: View {
    @ObservedObject var store: VLogsStore
    @State private var open = false
    @State private var draft = VLogsFilters()
    @State private var field: VLogsFilterKey?
    @State private var scope = VLogsQuery()
    @State private var window = VLogsWindow(range: .day)
    @State private var options: [Option] = []
    @State private var loading = false
    @State private var error: String?
    @State private var retry = UUID()
    @State private var statusInput = ""
    @FocusState private var focus: Input?
    private enum Input { case lower, upper, status }
    private struct Option: Identifiable { let id: String; let title: String; var hint = "" }
    private struct Work: Hashable { let key: VLogsFilterKey?; let revision: UUID; let retry: UUID }
    var body: some View {
        Button {
            draft = store.query.editableFilters; field = nil; error = nil; statusInput = ""
            scope = store.query; window = store.searchSnapshot?.window ?? store.query.fixedWindow ?? VLogsWindow(range: store.query.range)
            open = true
        } label: {
            Label("筛选" + (store.query.editableFilters.activeKeys.isEmpty ? "" : " · \(store.query.editableFilters.activeKeys.count)"), systemImage: "line.3.horizontal.decrease")
                .font(.system(size: 12)).lineLimit(1).fixedSize().frame(minHeight: 40)
                .foregroundStyle(store.query.editableFilters.activeKeys.isEmpty ? Color.primary : Color.accentColor)
        }.buttonStyle(.plain).accessibilityLabel("筛选日志，已选 \(store.query.editableFilters.activeKeys.count) 项")
        .sheet(isPresented: $open) {
            SettingsSheet(title: field?.title ?? "筛选条件",
                          onSave: commit, saveAccessibilityLabel: field == nil ? "应用筛选" : "完成当前条件") {
                content
            }
        }
    }
    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            if field != nil {
                HStack {
                    Button(action: returnToFilters) {
                        Label("筛选条件", systemImage: "chevron.left")
                            .font(.subheadline).frame(minHeight: 44)
                    }.accessibilityLabel("返回筛选条件")
                    Spacer()
                }
                .padding(.horizontal, 20)
            }
            ScrollView {
                VStack(spacing: 0) {
                    if let field {
                        if field == .statuses { statusEditor }
                        else if field.multiple { choices(field) } else { editor(field) }
                    } else {
                        ForEach(VLogsFilterKey.allCases) { key in
                            Button { field = key; error = nil } label: {
                                HStack(spacing: 10) {
                                    Text(key.title).fixedSize()
                                    Spacer(minLength: 0)
                                    Text(draft[key].summary(key)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                                    Image(systemName: "chevron.right").font(.system(size: 9)).foregroundStyle(.secondary)
                                }.font(.subheadline).padding(.vertical, 18).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                            Divider()
                        }
                    }
                }.padding(20)
            }.scrollDismissesKeyboard(.interactively)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Color(.systemGroupedBackground))
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                Divider()
                if let error { Text(error).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
                footer
            }.padding(.horizontal, 20).padding(.bottom, 12)
                .background(Color(.systemGroupedBackground))
        }
        .task(id: Work(key: field, revision: store.revision, retry: retry)) {
            guard let key = field, key.multiple, key != .statuses else { return }
            await loadOptions(key)
        }
    }
    private var footer: some View {
        HStack(spacing: 8) {
            Button(field == nil ? "清空条件" : "不限此项") { if let field { draft[field] = VLogsFilters()[field] } else { draft = VLogsFilters() }; if field == nil || field == .statuses { statusInput = "" }; error = nil; focus = nil }.font(.system(size: 12)).foregroundStyle(.secondary).fixedSize()
            Text("已选 \(draft.activeKeys.count) 项").font(.caption2).foregroundStyle(.secondary).fixedSize()
            Button(field == nil ? "应用筛选" : "完成", action: commit).buttonStyle(HakoActionButtonStyle())
        }
    }
    private func commit() {
        do {
            if field == nil || field == .statuses { try appendStatusInput() }
            if let key = field { try draft[key].validate(key); field = nil; focus = nil }
            else { _ = try draft.expression(grouping: store.grouping); store.applyFilters(draft); open = false }
            error = nil
        } catch { self.error = error.localizedDescription }
    }
    private func returnToFilters() {
        do {
            if field == .statuses { try appendStatusInput() }
            field = nil; error = nil; focus = nil
        } catch { self.error = error.localizedDescription }
    }
    private func choices(_ key: VLogsFilterKey) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if loading { ProgressView("正在读取选项…").font(.caption).padding(.vertical, 12) }
            ForEach(options) { option in
                choice(option, key: key)
            }
            if !loading && options.isEmpty { Text("当前来源与时间范围内暂无可选值。").font(.caption2).foregroundStyle(.secondary).padding(.vertical, 12) }
            Text("可多选，未选择表示不限。").font(.caption2).foregroundStyle(.secondary).padding(.top, 8)
            if error != nil { Button("重新读取选项") { retry = UUID() }.font(.caption).padding(.top, 6) }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func choice(_ option: Option, key: VLogsFilterKey) -> some View {
        Button {
            var values = draft[key].values
            if values.contains(option.id) { values.removeAll { $0 == option.id } } else { values.append(option.id) }
            draft[key].values = values; error = nil
        } label: {
            HStack(spacing: 9) {
                Image(systemName: draft[key].values.contains(option.id) ? "checkmark.square.fill" : "square").foregroundStyle(draft[key].values.contains(option.id) ? Color.accentColor : .secondary)
                VStack(alignment: .leading, spacing: 2) { Text(option.title).font(.system(size: 12)); if !option.hint.isEmpty { Text(option.hint).font(.caption2).foregroundStyle(.secondary) } }
                Spacer(minLength: 0)
            }.padding(.vertical, 10).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(draft[key].values.contains(option.id) ? .isSelected : [])
    }
    private var statusEditor: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(spacing: 0) {
                ForEach(VLogsStatusCode.classes, id: \.self) { value in choice(.init(id: value, title: value), key: .statuses) }
            }
            Divider()
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("精确状态码").font(.caption2).foregroundStyle(.secondary)
                    TextField("例如 404", text: $statusInput).font(.subheadline).keyboardType(.numberPad)
                        .focused($focus, equals: .status).accessibilityLabel("精确状态码")
                        .onSubmit(addStatus)
                }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle()).simultaneousGesture(TapGesture().onEnded { focus = .status })
                Button("添加", action: addStatus).font(.caption).padding(12).frame(minHeight: 44)
                    .disabled(statusInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            ForEach(draft[.statuses].values.filter { !VLogsStatusCode.classes.contains($0) }.sorted(), id: \.self) { code in
                HStack {
                    Text(code.isEmpty ? "（空）" : code).font(.subheadline).monospacedDigit()
                    Spacer(minLength: 8)
                    Button { draft[.statuses].values.removeAll { $0 == code } } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundStyle(.secondary).frame(minWidth: 44, minHeight: 44).accessibilityLabel("移除状态码 " + code)
                }
            }
            Text("分类可多选，精确状态码手动添加；任一条件匹配即可。未选择表示不限。")
                .font(.caption2).foregroundStyle(.secondary)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private func appendStatusInput() throws {
        guard !statusInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        try draft[.statuses].addStatus(statusInput)
        statusInput = ""
    }
    private func addStatus() {
        do { try appendStatusInput(); error = nil }
        catch { self.error = error.localizedDescription }
    }
    private func editor(_ key: VLogsFilterKey) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(key.numeric ? "以 \(key.unit) 为单位，可设置上下限。" : "按\(key.title)匹配日志。").font(.caption2).foregroundStyle(.secondary)
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
                ForEach(key.numeric ? VLogsFilterOperator.number : VLogsFilterOperator.text, id: \.self) { operation in
                    Button { draft[key].operation = operation; error = nil; focus = nil } label: {
                        Text(operation.title).font(.system(size: 12)).frame(maxWidth: .infinity, minHeight: 36)
                            .background(draft[key].operation == operation ? Color.primary : Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 7))
                            .foregroundStyle(draft[key].operation == operation ? Color(.systemBackground) : Color.primary)
                    }.buttonStyle(.plain).accessibilityAddTraits(draft[key].operation == operation ? .isSelected : [])
                }
            }
            if ![.empty, .notEmpty].contains(draft[key].operation) {
                inputRow(key.numeric ? (draft[key].operation == .between ? "最小值" : "阈值") + "（\(key.unit)）" : "匹配内容", key: key, upper: false)
                if key.numeric && draft[key].operation == .between { inputRow("最大值（\(key.unit)）", key: key, upper: true) }
            }
            if key == .duration || key == .size {
                HStack {
                    ForEach(key == .duration ? [500, 1000, 3000] : [100, 1024], id: \.self) { value in
                        Button("≥ \(value) \(key.unit)") { draft[key] = VLogsFilterValue(operation: .atLeast, text: String(value)); error = nil; focus = nil }.font(.caption2)
                    }
                }
            }
        }.padding(.vertical, 8)
    }
    private func inputRow(_ title: String, key: VLogsFilterKey, upper: Bool) -> some View {
        let input: Input = upper ? .upper : .lower
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption2).foregroundStyle(.secondary)
            TextField(key.numeric ? "填写数值" : key == .path ? "/api/" : "填写匹配内容", text: Binding(get: { upper ? draft[key].upper : draft[key].text }, set: { if upper { draft[key].upper = $0 } else { draft[key].text = $0 } }))
                .font(.subheadline).focused($focus, equals: input).keyboardType(key.numeric ? .decimalPad : .default)
                .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(title)
        }.padding(12).frame(maxWidth: .infinity, alignment: .leading).background(Color(.systemGroupedBackground), in: RoundedRectangle(cornerRadius: 9)).contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { focus = input })
    }
    private func loadOptions(_ key: VLogsFilterKey) async {
        let generation = store.revision
        loading = true; error = nil; options = []
        defer { if field == key { loading = false } }
        do {
            guard let connection = store.connection else { throw CancellationError() }
            let operation = try await VLogsStore.client(connection).operation()
            var result: [Option]
            if key == .groups {
                result = try await operation.groups(query: scope.sourceExpression, window: window, grouping: scope.displayGrouping).map { Option(id: $0.id, title: $0.label, hint: $0.kind.title) }
            } else {
                let values = try await operation.overviewValues(field: key.field, query: scope.sourceExpression, window: window)
                result = values.map { Option(id: $0.value, title: $0.value.isEmpty ? "（空）" : key == .levels ? $0.value.uppercased() : $0.value) }
            }
            try Task.checkCancellation()
            guard generation == store.revision, field == key else { return }
            for value in draft[key].values where !result.contains(where: { $0.id == value }) {
                result.append(Option(id: value, title: VLogsFilterValue(values: [value]).summary(key), hint: "已选 · 当前范围暂无数据"))
            }
            options = result
        } catch { if !HTTPTransport.isTaskCancellation(error), generation == store.revision, field == key { self.error = error.localizedDescription } }
    }
}
