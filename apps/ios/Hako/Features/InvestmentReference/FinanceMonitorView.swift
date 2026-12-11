import SwiftUI

private struct FinanceMonitorEditor: Identifiable {
    var id: String { rule.id }
    let rule: FinanceMonitorRule
}

enum FinanceMonitorStockSheet: Identifiable {
    case rule(FinanceMonitorRule)
    case event(FinanceMonitorEvent)
    var id: String {
        switch self { case .rule(let rule): "rule-" + rule.id; case .event(let event): "event-" + event.id }
    }
}

struct FinanceMonitorStockSections: View {
    let watch: ReferenceWatch
    @ObservedObject var monitor: FinanceMonitorStore
    @Binding var sheet: FinanceMonitorStockSheet?
    private var rules: [FinanceMonitorRule] { monitor.rules(for: watch) }
    var body: some View {
        Group {
            Section {
                if rules.isEmpty {
                    Text("还没有设置监控价位").foregroundStyle(.secondary).hakoFormRow()
                }
                ForEach(rules) { rule in
                    FinanceMonitorRuleRow(monitor: monitor, rule: rule) { sheet = .rule(rule) }
                }
                if let error = monitor.error {
                    Text(error).font(.caption).foregroundStyle(.red).hakoFormRow()
                    Button("重新加载监控") { Task { await monitor.refresh(force: true) } }.hakoFormRow()
                }
            } header: {
                HStack {
                    Text("价格监控")
                    Spacer()
                    Button { sheet = .rule(FinanceMonitorRule(id: "fr_" + UUID().uuidString, instrument: .init(watch))) } label: { Image(systemName: "plus").frame(minWidth: 44, minHeight: 34) }
                        .accessibilityLabel("添加监控价位")
                }
            } footer: {
                Text("交易时段每 5 分钟检查。同一类型、同一方向只提醒最深档；同阈值每天一次，达到更深档可再提醒。")
            }
            if let check = monitor.check(for: watch) {
                Section("最近检查") {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(check.statusText + (check.price.isEmpty ? "" : " · 价格 " + check.price + " " + watch.currency))
                        if !check.changePercent.isEmpty { Text("当日涨跌幅 " + check.changePercent + "%").font(.subheadline).monospacedDigit() }
                        Text(check.tradeDate + " · " + FinanceMonitorFormatting.time(check.finishedAt > 0 ? check.finishedAt : check.claimedAt))
                            .font(.caption).foregroundStyle(.secondary)
                        if !check.error.isEmpty { Text(FinanceMonitorFormatting.error(check.error)).font(.caption).foregroundStyle(.secondary) }
                        if check.status == "completed", !monitor.events.contains(where: { $0.checkId == check.id }) {
                            Text("未达到监控阈值，或该档当天已提醒。").font(.caption).foregroundStyle(.secondary)
                        }
                    }.hakoFormRow()
                    if let notice = monitor.events.first(where: { $0.checkId == check.id }) {
                        Button("查看本次通知") { sheet = .event(notice) }.hakoFormRow()
                    }
                }
            }
        }
    }
}

private struct FinanceMonitorRuleRow: View {
    @ObservedObject var monitor: FinanceMonitorStore
    let rule: FinanceMonitorRule
    let edit: () -> Void
    @State private var saving = false
    @State private var error: String?
    var body: some View {
        HStack(spacing: 12) {
            Button(action: edit) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(rule.summary).font(.headline).monospacedDigit()
                        if rule.importance == "critical" { Label("极其重要", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
                        else { Text("普通").font(.caption).foregroundStyle(.secondary) }
                    }
                    Text(rule.completedAt > 0 ? "已完成一次提醒" : rule.frequencyText + " · " + (rule.enabled ? "已启用" : "已暂停"))
                        .font(.caption).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Toggle("启用" + rule.summary + "监控", isOn: Binding(get: { rule.enabled }, set: { enabled in
                var updated = rule; updated.enabled = enabled
                saving = true
                Task {
                    defer { saving = false }
                    do { try await monitor.save(updated) } catch { self.error = error.localizedDescription }
                }
            })).labelsHidden().disabled(saving)
        }.hakoFormRow()
            .alert("监控未更新", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) { Button("好") { error = nil } } message: { Text(error ?? "") }
    }
}

struct FinanceMonitorRuleEditor: View {
    @ObservedObject var monitor: FinanceMonitorStore
    let initial: FinanceMonitorRule
    private let context: String
    @State private var draft: FinanceMonitorRule
    @State private var saving = false
    @State private var error: String?
    @State private var deleting = false
    @Environment(\.dismiss) private var dismiss
    init(monitor: FinanceMonitorStore, initial: FinanceMonitorRule) {
        self.monitor = monitor; self.initial = initial; _draft = State(initialValue: initial)
        context = monitor.scopeKey
    }
    var body: some View {
        SettingsSheet(title: initial.revision == 0 ? "添加监控" : "编辑监控", hasChanges: draft != initial,
                      isBusy: saving, onSave: { save() }, saveInProgress: saving, saveAccessibilityLabel: "保存监控") {
            Form {
                Section(initial.instrument.name + " · " + initial.instrument.symbol + " · " + initial.instrument.currency) {
                    Picker("监控类型", selection: Binding(get: { draft.kind }, set: { draft.kind = $0; draft.price = "" })) {
                        ForEach(FinanceMonitorKind.allCases) { Text($0.title).tag($0) }
                    }.pickerStyle(.menu).hakoFormRow()
                    Picker("触发条件", selection: $draft.condition) {
                        if draft.kind == .price { Text("小于").tag("lt"); Text("大于").tag("gt") }
                        else { Text("涨幅超过").tag("rise"); Text("跌幅超过").tag("fall") }
                    }.pickerStyle(.menu).hakoFormRow()
                    ReferenceField(draft.kind == .price ? "监控价格 · " + draft.instrument.currency : "涨跌幅阈值 · %", text: $draft.price, keyboard: .decimalPad)
                }
                Section {
                    Picker("重要性", selection: $draft.importance) {
                        Text("普通").tag("normal"); Text("极其重要").tag("critical")
                    }.pickerStyle(.menu).hakoFormRow()
                    Picker("提醒频率", selection: $draft.frequency) {
                        Text("每个交易日一次").tag("daily"); Text("仅提醒一次").tag("once")
                    }.pickerStyle(.menu).hakoFormRow()
                    Toggle("启用监控", isOn: $draft.enabled).hakoFormRow()
                    ReferenceField("备注", text: $draft.note, axis: .vertical)
                } header: { Text("提醒设置") } footer: {
                    Text(draft.importance == "critical" ? "每次触发发送 Hako 通知，并额外发送 Bark Critical Alert。" : "每次触发发送 Hako 通知，并保留通知历史。")
                }
                Section {
                    Text(draft.kind == .price ? "交易时段每 5 分钟检查，比较检查时的报价。" : "交易时段每 5 分钟检查，相对上一交易日收盘价计算。")
                        .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                    Text("同一阈值每个交易日最多触发一次。当前轮次已领取时，修改从下一轮检查生效。")
                        .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                    if let error { Text(error).foregroundStyle(.red).hakoFormRow() }
                }
                if initial.revision > 0 {
                    Section { Button("删除监控", role: .destructive) { deleting = true }.hakoFormRow() }
                }
            }.disabled(saving)
                .confirmationDialog("删除这个监控价位？", isPresented: $deleting, titleVisibility: .visible) {
                    Button("删除监控", role: .destructive) { saving = true; Task { defer { saving = false }; do { try await monitor.remove(initial); dismiss() } catch { self.error = error.localizedDescription } } }
                } message: { Text("已有通知和检查记录会保留。") }
        }
        .onChange(of: monitor.scopeKey) { _, _ in dismiss() }
    }
    private func save() {
        guard !saving else { return }
        guard context == monitor.scopeKey else { dismiss(); return }
        guard draft.validPrice else { error = draft.condition == "fall" ? "请输入大于 0、小于 100 的跌幅百分比，最多支持 6 位小数。" : "请输入大于 0 的有效阈值，最多支持 6 位小数。"; return }
        saving = true; error = nil
        Task { defer { saving = false }; do { try await monitor.save(draft); dismiss() } catch { self.error = error.localizedDescription } }
    }
}

struct FinanceNotificationCenter: View {
    @ObservedObject var monitor: FinanceMonitorStore
    @State private var filter = "全部"
    @State private var selected: FinanceMonitorEvent?
    @State private var checks = false
    private var events: [FinanceMonitorEvent] {
        monitor.events.filter { event in
            switch filter { case "未读": event.readAt == 0; case "极其重要": event.importance == "critical"; case "失败": event.deliveries.contains { ["failed", "unknown"].contains($0.status) }; default: true }
        }
    }
    var body: some View {
        SettingsSheet(title: "金融通知", onSave: { Task { await monitor.markAllRead() } }, saveAccessibilityLabel: "全部标为已读") {
            Form {
                Section {
                    Picker("通知筛选", selection: $filter) { ForEach(["全部", "未读", "极其重要", "失败"], id: \.self) { Text($0) } }
                        .pickerStyle(.segmented).hakoFormRow()
                }
                if let error = monitor.error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
                Section {
                    ForEach(events) { event in
                        Button { selected = event } label: {
                            HStack(alignment: .top, spacing: 10) {
                                Circle().fill(event.readAt == 0 ? Color.blue : Color.clear).frame(width: 7, height: 7).padding(.top, 7)
                                VStack(alignment: .leading, spacing: 7) {
                                    HStack {
                                        Text(event.instrument.name).font(.headline)
                                        if event.importance == "critical" { Text("极其重要").font(.caption).foregroundStyle(.orange) }
                                    }
                                    Text(event.body).font(.subheadline).foregroundStyle(.primary)
                                    Text(event.deliveries.map { $0.title + " · " + $0.statusText }.joined(separator: "  ")).font(.caption).foregroundStyle(.secondary)
                                    Text(FinanceMonitorFormatting.time(event.createdAt)).font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                        }.buttonStyle(.plain).hakoFormRow()
                    }
                    if events.isEmpty { Text(monitor.busy ? "正在加载金融通知…" : "没有符合条件的通知").foregroundStyle(.secondary).hakoFormRow() }
                    if monitor.snapshot?.nextCursor.isEmpty == false { Button("加载更多通知") { Task { await monitor.moreEvents() } }.disabled(monitor.busy).hakoFormRow() }
                }
                Section { Button { checks = true } label: { Label("检查记录", systemImage: "list.bullet.rectangle") }.hakoFormRow() }
            }.refreshable { await monitor.refresh(force: true) }
        }
        .task(id: monitor.scopeKey) { await monitor.refresh(force: true); await openRequested() }
        .onChange(of: monitor.requestedEventID) { _, _ in Task { await openRequested() } }
        .sheet(item: $selected) { FinanceMonitorEventView(monitor: monitor, event: $0) }
        .sheet(isPresented: $checks) { FinanceMonitorChecksView(monitor: monitor) }
    }
    private func openRequested() async {
        guard let id = monitor.requestedEventID else { return }
        if let event = await monitor.event(id: id) { selected = event; monitor.requestedEventID = nil }
    }
}

struct FinanceMonitorEventView: View {
    @ObservedObject var monitor: FinanceMonitorStore
    let event: FinanceMonitorEvent
    @State private var expanded: String?
    @State private var error: String?
    @State private var retry: FinanceMonitorDelivery?
    @State private var stock: ReferenceWatch?
    @State private var loaded: FinanceMonitorEvent?
    private var current: FinanceMonitorEvent { monitor.events.first { $0.id == event.id } ?? loaded ?? event }
    var body: some View {
        SettingsSheet(title: "通知详情") {
            Form {
                Section(FinanceMonitorFormatting.time(event.createdAt)) {
                    if event.importance == "critical" { Label("极其重要", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).hakoFormRow() }
                    Text(event.title).font(.title3.weight(.semibold)).hakoFormRow()
                    Text(event.instrument.symbol).foregroundStyle(.secondary).hakoFormRow()
                    VStack(alignment: .leading, spacing: 6) { Text(event.quoteKind == "open" ? "当日开盘价" : "触发时价格").font(.subheadline).foregroundStyle(.secondary); Text(event.price + " " + event.instrument.currency).font(.largeTitle.weight(.semibold)).monospacedDigit() }.hakoFormRow()
                    if !event.changePercent.isEmpty { LabeledContent("当日涨跌幅", value: event.changePercent + "%").monospacedDigit().hakoFormRow() }
                    if !event.previousClose.isEmpty { LabeledContent("昨收", value: event.previousClose + " " + event.instrument.currency).hakoFormRow() }
                    if !event.sourceTime.isEmpty { LabeledContent("行情时间", value: FinanceMonitorFormatting.quoteTime(event.sourceTime, market: event.instrument.market)).hakoFormRow() }
                }
                Section("命中价位") {
                    ForEach(event.hits) { hit in
                        LabeledContent(hit.rule.summary, value: "已提醒").hakoFormRow()
                        ForEach(hit.covered) { rule in LabeledContent(rule.summary, value: "被更深价位覆盖").foregroundStyle(.secondary).hakoFormRow() }
                    }
                }
                Section {
                    ForEach(current.deliveries) { delivery in
                        Button { expanded = expanded == delivery.id ? nil : delivery.id } label: {
                            HStack { Text(delivery.title); Spacer(); Text(delivery.statusText).foregroundStyle(delivery.status == "failed" ? Color.red : Color.secondary); Image(systemName: expanded == delivery.id ? "chevron.up" : "chevron.down").font(.caption) }
                        }.buttonStyle(.plain).hakoFormRow()
                        if expanded == delivery.id {
                            Text(FinanceMonitorFormatting.time(delivery.updatedAt) + (delivery.error.isEmpty ? "" : " · " + FinanceMonitorFormatting.error(delivery.error))).font(.caption).foregroundStyle(.secondary).hakoFormRow()
                            if delivery.retryable { Button("重新发送 Bark") { retry = delivery }.hakoFormRow() }
                        }
                    }
                } header: { Text("推送结果") } footer: { Text("渠道已受理不代表设备已展示通知。") }
                if let error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
                Section {
                    Button("查看股票") {
                        stock = InvestmentReferenceStore.shared.watch.first { event.instrument.matches($0) } ?? ReferenceWatch(id: UUID(), name: event.instrument.name, symbol: event.instrument.symbol, market: event.instrument.market == "CN_A" ? (event.instrument.assetType == "etf" ? "A-ETF" : "A") : event.instrument.market == "US" && event.instrument.assetType == "etf" ? "US-ETF" : event.instrument.market, exchange: event.instrument.exchange)
                    }.hakoFormRow()
                }
            }.refreshable { await monitor.refresh(force: true); loaded = await monitor.event(id: event.id, force: true) }
        }
        .task { await monitor.markRead(event); loaded = await monitor.event(id: event.id, force: true) }
        .confirmationDialog("重新发送 Bark？", isPresented: Binding(get: { retry != nil }, set: { if !$0 { retry = nil } }), titleVisibility: .visible) {
            Button("重新发送") { if let retry { Task { do { try await monitor.retry(delivery: retry) } catch { self.error = error.localizedDescription } } }; retry = nil }
        } message: { Text("结果未确认时，之前的推送可能已经到达。请先核对设备，重发可能产生重复通知。") }
        .sheet(item: $stock) { ReferenceStockDetail(store: .shared, item: $0) }
    }
}

struct FinanceMonitorChecksView: View {
    @ObservedObject var monitor: FinanceMonitorStore
    @State private var retry: FinanceMonitorCheck?
    @State private var error: String?
    var body: some View {
        SettingsSheet(title: "检查记录") {
            Form {
                ForEach(monitor.checks) { check in
                    Section(check.instrument.name + " · " + check.tradeDate) {
                        LabeledContent("状态", value: check.statusText).hakoFormRow()
                        if !check.price.isEmpty { LabeledContent(check.quoteKind == "open" ? "开盘价" : "检查时价格", value: check.price + " " + check.instrument.currency).hakoFormRow() }
                        if !check.changePercent.isEmpty { LabeledContent("当日涨跌幅", value: check.changePercent + "%").hakoFormRow() }
                        LabeledContent("计划检查", value: FinanceMonitorFormatting.time(check.scheduledAt)).hakoFormRow()
                        LabeledContent("执行次数", value: String(check.attempt)).hakoFormRow()
                        if !check.error.isEmpty { Text(FinanceMonitorFormatting.error(check.error)).font(.caption).foregroundStyle(.secondary).hakoFormRow() }
                        if check.retryable { Button("请求青龙重新检查") { retry = check }.hakoFormRow() }
                    }
                }
                if monitor.checks.isEmpty { Section { Text("暂无检查记录").foregroundStyle(.secondary).hakoFormRow() } }
                if let error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
            }.refreshable { await monitor.refresh(force: true) }
        }
        .task { await monitor.refresh(force: true) }
        .confirmationDialog("重新检查这只股票？", isPresented: Binding(get: { retry != nil }, set: { if !$0 { retry = nil } }), titleVisibility: .visible) {
            Button("重新检查") { if let retry { Task { do { try await monitor.retry(check: retry) } catch { self.error = error.localizedDescription } } }; retry = nil }
        } message: { Text("青龙会按该次冻结的阈值重新检查：" + (retry?.rules.map(\.summary).joined(separator: "、") ?? "") + "。仅能在该五分钟轮次结束前重查；已完成的检查不能重复执行。") }
    }
}

struct FinanceMonitorManagementView: View {
    @ObservedObject var monitor: FinanceMonitorStore
    @State private var editor: FinanceMonitorEditor?
    @State private var checks = false
    @State private var registrationError: String?
    @State private var permissionSaving = false
    var body: some View {
        SettingsSheet(title: "青龙监控") {
            Form {
                Section {
                    ForEach(monitor.snapshot?.applications ?? []) { application in
                        Toggle(application.name, isOn: Binding(get: { application.financeMonitorEnabled }, set: { enabled in
                            permissionSaving = true
                            Task {
                                defer { permissionSaving = false }
                                do { try await monitor.setPermission(application, enabled: enabled) }
                                catch { registrationError = error.localizedDescription }
                            }
                        })).disabled(permissionSaving || !application.enabled).hakoFormRow()
                    }
                    if monitor.snapshot?.applications.isEmpty == true { Text("先在 Hako 服务中登记青龙应用").foregroundStyle(.secondary).hakoFormRow() }
                } header: { Text("允许执行监控的应用") } footer: {
                    Text("开启投资记账行情同步所用的青龙应用，即可复用原 Client ID 和 Secret。此权限只允许领取检查、上报结果和处理 Bark 任务。")
                }
                Section("执行状态") {
                    LabeledContent("检查方式", value: "同一股票复用一次报价").hakoFormRow()
                    LabeledContent("执行时间", value: "交易时段每 5 分钟").hakoFormRow()
                    LabeledContent("告警去重", value: "同一阈值每天一次").hakoFormRow()
                    if let worker = monitor.snapshot?.workers.first { LabeledContent("最近连接", value: FinanceMonitorFormatting.time(worker.lastSeen)).hakoFormRow() }
                    else { Text("青龙尚未连接金融监控接口").foregroundStyle(.secondary).hakoFormRow() }
                    Button("查看检查记录") { checks = true }.hakoFormRow()
                    ForEach(monitor.snapshot?.calendarRequests ?? []) { calendar in
                        Text(calendar.title + "缺少已确认交易日历，补齐后才能检查。")
                            .font(.caption).foregroundStyle(.orange).hakoFormRow()
                    }
                }
                Section("推送渠道") {
                    LabeledContent("Hako 推送", value: monitor.snapshot?.apnsConfigured == true ? "已配置" : "未配置").hakoFormRow()
                    LabeledContent("接收设备", value: monitor.snapshot?.deviceRegistered == true ? "已登记" : "未登记").hakoFormRow()
                    if monitor.snapshot?.deviceRegistered != true {
                        Button("登记本机接收 Hako 通知") {
                            Task {
                                do { try await RemoteNotificationRegistration.prepare(); await monitor.refresh(force: true) }
                                catch { registrationError = error.localizedDescription }
                            }
                        }.hakoFormRow()
                    }
                    LabeledContent("Bark", value: "极其重要时由青龙发送").hakoFormRow()
                    Text("青龙复用投资记账行情同步的 Client ID 和 Secret，需在本页单独允许该应用执行监控。行情接口地址与 Bark 凭据在青龙环境变量中配置。")
                        .font(.caption).foregroundStyle(.secondary).hakoFormRow()
                }
                Section("全部监控") {
                    ForEach(monitor.rules) { rule in
                        Button { editor = .init(rule: rule) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(rule.instrument.name + " · " + rule.summary)
                                Text(rule.importanceText + " · " + (rule.enabled ? "已启用" : "已暂停")).font(.caption).foregroundStyle(.secondary)
                            }
                        }.buttonStyle(.plain).hakoFormRow()
                    }
                    if monitor.rules.isEmpty { Text("在股票详情页添加监控价位").foregroundStyle(.secondary).hakoFormRow() }
                }
                if let error = monitor.error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
                if let registrationError { Section { Text(registrationError).foregroundStyle(.red).hakoFormRow() } }
            }.refreshable { await monitor.refresh(force: true) }
        }
        .task { await monitor.refresh(force: true) }
        .sheet(item: $editor) { FinanceMonitorRuleEditor(monitor: monitor, initial: $0.rule) }
        .sheet(isPresented: $checks) { FinanceMonitorChecksView(monitor: monitor) }
    }
}
