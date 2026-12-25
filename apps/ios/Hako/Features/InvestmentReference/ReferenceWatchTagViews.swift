import SwiftUI

private extension View {
    func watchSheetBackground() -> some View {
        scrollContentBackground(.hidden)
            .background(HakoStyle.background)
            .presentationBackground(HakoStyle.background)
    }
}

private extension ReferenceWatchTag.Tint {
    var color: Color {
        switch self {
        case .blue: HakoStyle.link
        case .orange: HakoStyle.adaptive(0x925600, 0xf6b95c)
        case .purple: HakoStyle.adaptive(0x6e42bb, 0xb69aff)
        case .teal: HakoStyle.adaptive(0x027162, 0x59d7bc)
        case .red: HakoStyle.adaptive(0xad313b, 0xff8f97)
        case .pink: HakoStyle.adaptive(0x992879, 0xee93d9)
        case .green: HakoStyle.adaptive(0x496712, 0xb3d66c)
        }
    }
}

struct ReferenceTagFilters: View {
    let tags: [ReferenceWatchTag]
    @Binding var selection: UUID?
    @Binding var managesTags: Bool

    var body: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal) {
                    HStack(spacing: 7) {
                        filter(nil)
                        ForEach(tags) { tag in filter(tag) }
                    }
                }
                .scrollIndicators(.hidden)
                .onChange(of: selection, initial: true) { _, id in
                    proxy.scrollTo(id?.uuidString ?? "all", anchor: .center)
                }
                .onChange(of: managesTags) { _, presented in
                    if !presented { proxy.scrollTo(selection?.uuidString ?? "all", anchor: .center) }
                }
            }
            Button { managesTags = true } label: {
                Image(systemName: "list.bullet.indent").font(.title3)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("管理标签")
        }
    }

    private func filter(_ tag: ReferenceWatchTag?) -> some View {
        let selected = selection == tag?.id
        return Button { selection = tag?.id } label: {
            HStack(spacing: 6) {
                if let tag { Circle().fill(tag.tint.color).frame(width: 7, height: 7) }
                Text(tag?.name ?? "全部").font(.subheadline.weight(selected ? .semibold : .regular))
            }
            .padding(.horizontal, 13).padding(.vertical, 8)
            .foregroundStyle(selected ? HakoStyle.adaptive(0xffffff, 0x142239) : HakoStyle.text)
            .background(selected ? HakoStyle.adaptive(0x243956, 0xe8f1ff) : HakoStyle.adaptive(0xe8e8ed, 0x2b2b30), in: Capsule())
            .frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
        .id(tag?.id.uuidString ?? "all")
    }
}

struct ReferenceWatchOrderSheet: View {
    @ObservedObject var store: InvestmentReferenceStore
    let original: ReferenceWatchOrder
    let onSaved: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var stocks: [ReferenceWatch]
    @State private var saving = false
    @State private var error: String?

    init(store: InvestmentReferenceStore, original: ReferenceWatchOrder, onSaved: @escaping () -> Void) {
        self.store = store
        self.original = original
        self.onSaved = onSaved
        _stocks = State(initialValue: original.items)
    }

    var body: some View {
        let changed = stocks != original.items
        SettingsSheet(title: "股票排序", hasChanges: changed, isBusy: saving,
                      saveEnabled: changed && !store.syncingWatch, onSave: save, saveInProgress: saving,
                      detents: [.fraction(0.72), .large], saveAccessibilityLabel: "保存排序") {
            ScrollViewReader { proxy in
                List {
                    Section {
                        ForEach(Array(stocks.enumerated()), id: \.element.id) { index, item in
                            HStack(spacing: 8) {
                                Text(String(format: "%02d", index + 1))
                                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                stockInfo(item)
                                Button {
                                    guard let position = stocks.firstIndex(where: { $0.id == item.id }) else { return }
                                    withAnimation {
                                        stocks.move(fromOffsets: IndexSet(integer: position), toOffset: 0)
                                        proxy.scrollTo("order-header", anchor: .top)
                                    }
                                } label: {
                                    Image(systemName: "arrow.up.to.line").foregroundStyle(HakoStyle.link)
                                        .frame(width: 44, height: 44).contentShape(Rectangle())
                                }
                                .buttonStyle(.plain).disabled(index == 0)
                                .accessibilityLabel("将\(item.displayName)移到最前")
                            }
                            .frame(minHeight: 48).hakoFormRow()
                            .hakoReorderRow(showsSeparator: index != stocks.count - 1)
                            .id(item.id)
                        }
                        .onMove { offsets, destination in
                            stocks.move(fromOffsets: offsets, toOffset: destination)
                        }
                    } header: {
                        HStack(spacing: 6) {
                            if let tag = original.tag {
                                Circle().fill(tag.tint.color).frame(width: 7, height: 7)
                            }
                            Text(original.tag?.name ?? "全部自选")
                            Text("· \(stocks.count) 只")
                        }.textCase(nil).id("order-header")
                    } footer: {
                        Text(original.tag == nil
                             ? "拖动右侧横线排序，点箭头置顶。各标签共用此顺序。"
                             : "拖动右侧横线排序，点箭头移到本组最前。其他股票的位置不变。")
                    }
                }
                .watchSheetBackground()
                .environment(\.editMode, .constant(.active))
                .disabled(saving)
            }
        }
        .alert("排序未保存", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("好") { error = nil }
        } message: { Text(error ?? "") }
    }

    private func stockInfo(_ item: ReferenceWatch) -> some View {
        let price = store.value(item.quoteID, "close")
        let change = store.value(item.quoteID, item.usesTushare ? "pct_chg" : "percent_change")
        let stacked = dynamicTypeSize.isAccessibilitySize
        let layout = stacked ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                             : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            ReferenceTitle(item.name, subtitle: item.symbol)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: stacked ? .leading : .trailing, spacing: 3) {
                Text(ReferenceFormatting.number(price)).font(.subheadline.weight(.medium))
                Text(ReferenceFormatting.number(change, signed: true) + (change == nil ? "" : "%"))
                    .font(.caption)
                    .foregroundStyle((change ?? 0) == 0 ? Color.secondary : (change ?? 0) > 0 ? Color.green : Color.red)
            }.monospacedDigit().fixedSize(horizontal: !stacked, vertical: true)
        }
    }

    private func save() {
        guard !saving else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await store.reorderWatch(stocks.map(\.id), from: original)
                onSaved()
                dismiss()
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }
}

struct ReferenceTagManager: View {
    @ObservedObject var store: InvestmentReferenceStore
    @State private var editing: ReferenceWatchTag?
    @State private var error: String?

    var body: some View {
        SettingsSheet(title: "管理标签", isBusy: store.syncingWatch, detents: [.medium, .large]) {
            List {
                Section {
                    ForEach(store.watchTags.tags) { tag in
                        Button { editing = tag } label: {
                            HStack(spacing: 10) {
                                Circle().fill(tag.tint.color).frame(width: 11, height: 11)
                                Text(tag.name)
                                if tag.isHighDividend {
                                    Text("内置").font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text("\(tag.members.count) 只").font(.subheadline).foregroundStyle(.secondary)
                                ReferenceChevron()
                            }.frame(minHeight: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).hakoFormRow()
                        .hakoReorderRow(showsSeparator: tag.id != store.watchTags.tags.last?.id)
                    }
                    .onMove { offsets, to in
                        error = nil
                        Task {
                            do { try await store.changeTags { $0.tags.move(fromOffsets: offsets, toOffset: to) } }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                } footer: {
                    Text("拖动右侧横线调整顺序。「全部」固定在首位。「高股息」可换色和排序，不能改名或删除。")
                }
                Section {
                    Button { editing = newTag(in: store.watchTags) } label: {
                        Label("新建标签", systemImage: "plus")
                    }.hakoFormRow()
                    if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
                }
                .listRowBackground(HakoStyle.card)
            }
            .watchSheetBackground()
            .environment(\.editMode, .constant(.active))
            .disabled(store.syncingWatch)
        }
        .sheet(item: $editing) { tag in ReferenceTagEditor(store: store, initial: tag) }
    }
}

private func newTag(in catalog: ReferenceWatchTags) -> ReferenceWatchTag {
    let used = Set(catalog.tags.map(\.tint))
    let tint = ReferenceWatchTag.Tint.allCases.first { !used.contains($0) } ?? .blue
    return .init(id: UUID(), name: "", tint: tint)
}

private struct ReferenceTagEditor: View {
    @ObservedObject var store: InvestmentReferenceStore
    let initial: ReferenceWatchTag
    var created: ((UUID) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var tint: ReferenceWatchTag.Tint
    @State private var deleting = false
    @State private var error: String?

    init(store: InvestmentReferenceStore, initial: ReferenceWatchTag, created: ((UUID) -> Void)? = nil) {
        self.store = store
        self.initial = initial
        self.created = created
        _name = State(initialValue: initial.name)
        _tint = State(initialValue: initial.tint)
    }

    var body: some View {
        let isNew = initial.name.isEmpty
        let changed = name != initial.name || tint != initial.tint
        let issue = store.watchTags.nameError(name, excluding: initial.id)
        SettingsSheet(title: isNew ? "新建标签" : "编辑标签", hasChanges: changed, isBusy: store.syncingWatch,
                      saveEnabled: changed && issue == nil, onSave: save,
                      detents: [.medium, .large], saveAccessibilityLabel: "保存标签") {
            Form {
                Section {
                    if initial.isHighDividend {
                        LabeledContent("标签名称", value: initial.name).hakoFormRow()
                        Text("加入此标签的股票会在自选列表显示近 12 个月股息率。")
                            .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
                    } else {
                        ReferenceField("标签名称", text: $name)
                    }
                    if !name.isEmpty, let issue { Text(issue).foregroundStyle(.red).hakoFormRow() }
                }
                .listRowBackground(HakoStyle.card)
                Section("标签颜色") {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 40), spacing: 2)], spacing: 4) {
                        ForEach(ReferenceWatchTag.Tint.allCases, id: \.self) { option in
                            Button { tint = option } label: {
                                Circle().fill(option.color).frame(width: 30, height: 30)
                                    .overlay {
                                        if tint == option {
                                            Image(systemName: "checkmark").font(.subheadline.bold())
                                                .foregroundStyle(HakoStyle.background)
                                        }
                                    }
                                    .frame(minWidth: 40, minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain).accessibilityLabel(option.rawValue)
                            .accessibilityAddTraits(tint == option ? .isSelected : [])
                        }
                    }.hakoFormRow()
                }
                .listRowBackground(HakoStyle.card)
                if !isNew && !initial.isHighDividend {
                    Section {
                        Button("删除标签", role: .destructive) { deleting = true }.hakoFormRow()
                    }
                    .listRowBackground(HakoStyle.card)
                }
                if let error {
                    Text(error).foregroundStyle(.red).hakoFormRow().listRowBackground(HakoStyle.card)
                }
            }
            .watchSheetBackground()
            .disabled(store.syncingWatch)
            .confirmationDialog("删除「\(initial.name)」？", isPresented: $deleting, titleVisibility: .visible) {
                Button("删除标签", role: .destructive) {
                    submit(deleting: true)
                }
            } message: { Text("关联的股票仍保留在自选中。") }
        }
    }

    private func save() { submit(deleting: false) }

    private func submit(deleting: Bool) {
        Task {
            do {
                try await store.changeTags { catalog in
                    if !initial.name.isEmpty && !catalog.tags.contains(initial) {
                        throw ReferenceFailure.invalid("标签已变化，请重新打开后编辑。")
                    }
                    if deleting { catalog.tags.removeAll { $0.id == initial.id } }
                    else { try catalog.put(id: initial.id, name: name, tint: tint) }
                }
                if initial.name.isEmpty { created?(initial.id) }
                dismiss()
            } catch { self.error = error.localizedDescription }
        }
    }
}

// Keep each chip at its intrinsic width and wrap whole chips onto the next line.
private struct ReferenceTagLayout: Layout {
    private func layout(_ width: CGFloat, _ views: Subviews) -> (CGSize, [CGRect]) {
        var x: CGFloat = 0, y: CGFloat = 0, height: CGFloat = 0, right: CGFloat = 0
        var frames: [CGRect] = []
        for view in views {
            let size = view.sizeThatFits(.init(width: width.isFinite ? width : nil, height: nil))
            if x > 0 && x + size.width > width {
                y += height + 8
                x = 0
                height = 0
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            right = max(right, x + size.width)
            x += size.width + 8
            height = max(height, size.height)
        }
        return (CGSize(width: right, height: y + height), frames)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        layout(proposal.width ?? .infinity, subviews).0
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let frames = layout(bounds.width, subviews).1
        for (view, frame) in zip(subviews, frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       anchor: .topLeading, proposal: ProposedViewSize(frame.size))
        }
    }
}

struct ReferenceStockTagRow: View {
    @ObservedObject var store: InvestmentReferenceStore
    let stock: ReferenceWatch
    @State private var editing = false

    var body: some View {
        let tags = store.watchTags.tags(for: stock.id)
        Button { editing = true } label: {
            HStack {
                if tags.isEmpty { Text("暂无标签").foregroundStyle(.secondary) }
                else {
                    ReferenceTagLayout {
                        ForEach(tags) { tag in
                            Text(tag.name).font(.subheadline).foregroundStyle(tag.tint.color)
                                .padding(.horizontal, 10).padding(.vertical, 5)
                                .background(tag.tint.color.opacity(0.13), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
                Spacer(minLength: 2)
                HStack(spacing: 4) {
                    Text(tags.isEmpty ? "添加标签" : "编辑标签")
                    Image(systemName: "chevron.right").font(.caption)
                }.foregroundStyle(HakoStyle.link).layoutPriority(1)
            }.font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .sheet(isPresented: $editing) {
            ReferenceTagSelection(store: store, existing: stock) { _ in editing = false }
        }
    }
}

struct ReferenceTagSelection: View {
    @ObservedObject var store: InvestmentReferenceStore
    private let candidate: ReferenceCandidate?
    private let existing: ReferenceWatch?
    @State private var initial: Set<UUID>
    private let saved: (Set<UUID>) -> Void
    @State private var selected: Set<UUID>
    @State private var creating: ReferenceWatchTag?
    @State private var saving = false
    @State private var error: String?

    init(store: InvestmentReferenceStore, candidate: ReferenceCandidate? = nil, existing: ReferenceWatch?,
         filter: UUID? = nil, saved: @escaping (Set<UUID>) -> Void) {
        self.store = store
        self.candidate = candidate
        self.existing = existing
        self.saved = saved
        let assigned = existing.map { store.watchTags.tags(for: $0.id).map(\.id) } ?? []
        _initial = State(initialValue: Set(assigned))
        _selected = State(initialValue: Set(assigned + [filter].compactMap { $0 }))
    }

    var body: some View {
        let adding = existing == nil
        let changed = selected != initial
        SettingsSheet(title: adding ? "添加" : "编辑股票标签", hasChanges: changed,
                      isBusy: saving, saveEnabled: (adding || changed) && !store.syncingWatch,
                      onSave: save, saveInProgress: saving, detents: [.medium, .large],
                      saveAccessibilityLabel: adding ? "添加到自选" : "保存股票标签") {
            Form {
                Section {
                    if let candidate {
                        ReferenceTitle(candidate.name, subtitle: candidate.symbol + " · " + candidate.marketLabel).hakoFormRow()
                    } else if let existing {
                        ReferenceTitle(existing.displayName, subtitle: existing.displaySubtitle).hakoFormRow()
                    }
                }
                .listRowBackground(HakoStyle.card)
                Section {
                    ReferenceTagLayout {
                        ForEach(store.watchTags.tags) { tag in option(tag) }
                        Button { creating = newTag(in: store.watchTags) } label: {
                            Label("新建标签", systemImage: "plus").font(.subheadline)
                                .foregroundStyle(HakoStyle.link).padding(.horizontal, 12).padding(.vertical, 10)
                                .overlay(Capsule().strokeBorder(HakoStyle.link.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                        }.buttonStyle(.plain)
                    }.padding(.vertical, 6).hakoFormRow()
                } header: {
                    Text("标签（选填） · 已选 \(selected.count) 个")
                } footer: {
                    Text("可多选。不选标签时，股票只显示在「全部」中。")
                }
                .listRowBackground(HakoStyle.card)
                if let error {
                    Text(error).foregroundStyle(.red).hakoFormRow().listRowBackground(HakoStyle.card)
                }
                if adding {
                    Button("添加到自选", action: save).buttonStyle(HakoActionButtonStyle())
                        .disabled(store.syncingWatch).hakoFormRow()
                        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
                }
            }
            .watchSheetBackground()
            .disabled(saving)
        }
        .sheet(item: $creating) { tag in
            ReferenceTagEditor(store: store, initial: tag) { id in selected.insert(id) }
        }
        .onChange(of: store.watchTags) { _, catalog in
            selected.formIntersection(catalog.tags.map(\.id))
            guard let existing else { return }
            let current = Set(catalog.tags(for: existing.id).map(\.id))
            if current != initial {
                initial = current
                selected = current
                if !saving { error = "股票标签已在其他设备更新，请重新选择。" }
            }
        }
    }

    private func option(_ tag: ReferenceWatchTag) -> some View {
        let on = selected.contains(tag.id)
        return Button {
            if on { selected.remove(tag.id) } else { selected.insert(tag.id) }
        } label: {
            HStack(spacing: 6) {
                Circle().fill(tag.tint.color).frame(width: 7, height: 7)
                Text(tag.name)
                if on { Image(systemName: "checkmark").font(.caption.bold()) }
            }.font(.subheadline)
                .foregroundStyle(on ? tag.tint.color : HakoStyle.text)
                .padding(.horizontal, 13).padding(.vertical, 10)
                .background(on ? tag.tint.color.opacity(0.14) : HakoStyle.background, in: Capsule())
                .overlay(Capsule().strokeBorder(on ? tag.tint.color : .clear))
        }.buttonStyle(.plain).accessibilityAddTraits(on ? .isSelected : [])
    }

    private func save() {
        guard !saving else { return }
        saving = true
        error = nil
        Task {
            defer { saving = false }
            do {
                if let existing {
                    if let candidate, candidate.watch().isETF != existing.isETF {
                        throw ReferenceFailure.invalid("该代码已按另一种标的类型添加。")
                    }
                    try await store.setTags(selected, for: existing.id)
                } else if let candidate {
                    try await store.add(candidate, tags: selected)
                }
                saved(selected)
            } catch is CancellationError { }
            catch { self.error = error.localizedDescription }
        }
    }
}
