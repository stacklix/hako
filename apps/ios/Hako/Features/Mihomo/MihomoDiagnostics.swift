import SwiftUI

enum MihomoPage: String, Identifiable { case rules = "规则", logs = "实时日志", dns = "DNS 查询", cache = "缓存管理", kernel = "内核管理"; var id: Self { self } }

struct MihomoPageView: View {
    @ObservedObject var store: MihomoStore
    let page: MihomoPage
    var body: some View {
        SettingsSheet(title: page.rawValue) {
            Group {
                switch page {
                case .rules: MihomoRulesView(store: store)
                case .logs: MihomoLogsView(store: store)
                case .dns: MihomoDNSView(store: store)
                case .cache: MihomoCacheView(store: store)
                case .kernel: MihomoKernelView(store: store)
                }
            }.background(MihomoStyle.background)
        }
    }
}

struct MihomoRulesView: View {
    @ObservedObject var store: MihomoStore
    @State private var search = ""
    @State private var rules: [MihomoJSON] = []
    @State private var error: String?
    @State private var nonce = UUID()
    @State private var loading = false
    init(store: MihomoStore) {
        self.store = store; _rules = State(initialValue: store.rules)
    }
    private var filtered: [MihomoJSON] {
        rules.filter { search.isEmpty || [$0["type"].text, $0["payload"].text, $0["proxy"].text].joined(separator: " ").localizedCaseInsensitiveContains(search) }
    }
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                MihomoSearchField(title: "搜索规则", placeholder: "类型、匹配内容或策略", text: $search)
                HStack { Text("\(rules.count) 条规则 · 匹配 \(filtered.count) 条").font(.caption); Spacer(); Button("刷新") { nonce = UUID() }.disabled(loading) }
                if loading { ProgressView() }
                if let error { MihomoNotice(text: error, error: true) }
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(filtered.enumerated()), id: \.offset) { index, rule in
                        VStack(alignment: .leading, spacing: 7) {
                            Text(rule["payload"].text.isEmpty ? "所有流量" : rule["payload"].text).font(.subheadline)
                            Text(rule["type"].text + " → " + rule["proxy"].text).font(.caption).foregroundStyle(.secondary)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 12).textSelection(.enabled)
                        if index < filtered.count - 1 { Divider() }
                    }
                    if filtered.isEmpty { Text("暂无匹配规则").font(.subheadline).foregroundStyle(.secondary).padding(.vertical, 16) }
                }.mihomoCard()
            }.padding(20)
        }.task(id: nonce) {
            loading = true; defer { loading = false }
            do {
                let operation = try await store.operation(), result = try await operation.call(.core, ["rules"])
                guard let values = result["rules"].array else { throw MihomoFailure(message: "规则响应格式错误。") }
                try Task.checkCancellation(); rules = values; error = nil
            } catch is CancellationError { } catch { self.error = error.localizedDescription }
        }
    }
}

struct MihomoDNSView: View {
    @ObservedObject var store: MihomoStore
    @State private var name = ""
    @State private var type = "A"
    @State private var result: MihomoJSON?
    @State private var error: String?
    @State private var querying = false
    @State private var queryTask: Task<Void, Never>?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(spacing: 16) {
                    MihomoField(title: "域名", text: $name)
                    Picker("记录类型", selection: $type) { ForEach(["A", "AAAA", "CNAME", "MX", "TXT"], id: \.self) { Text($0).tag($0) } }
                }.mihomoCard()
                Button(querying ? "正在查询…" : "查询") { query() }.buttonStyle(HakoActionButtonStyle()).disabled(querying || name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let error { MihomoNotice(text: error, error: true) }
                if let result {
                    LabeledContent("DNS 状态码", value: result["Status"].int.map(String.init) ?? "未提供").mihomoCard()
                    ForEach(Array((result["Answer"].array ?? []).enumerated()), id: \.offset) { _, answer in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(answer["data"].text).textSelection(.enabled)
                                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                            Text("\(answer["name"].text) · TYPE \(answer["type"].int ?? 0) · TTL \(answer["TTL"].int ?? 0)s").font(.caption).foregroundStyle(.secondary)
                        }.mihomoCard()
                    }
                    if result["Answer"].array?.isEmpty != false { Text("本次查询未返回 Answer 记录。").font(.footnote).foregroundStyle(.secondary) }
                }
            }.padding(20)
        }.onDisappear { queryTask?.cancel() }
    }
    private func query() {
        querying = true; error = nil; result = nil
        let domain = name.trimmingCharacters(in: .whitespacesAndNewlines), queryType = type
        queryTask = Task {
            defer { querying = false }
            do {
                let operation = try await store.operation()
                let value = try await operation.call(.core, ["dns", "query"], query: [.init(name: "name", value: domain), .init(name: "type", value: queryType)])
                guard value["Status"].int != nil else { throw MihomoFailure(message: "DNS 响应格式错误。") }
                try Task.checkCancellation(); result = value
            } catch is CancellationError { } catch { self.error = error.localizedDescription }
        }
    }
}

struct MihomoKernelView: View {
    @ObservedObject var store: MihomoStore
    @State private var action: MihomoAction?
    @State private var restartConfirmation = false
    @Environment(\.scenePhase) private var phase
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(spacing: 14) {
                    LabeledContent("状态", value: store.data["kernel"]?["status"].text ?? "未读取")
                    LabeledContent("版本", value: store.data["kernel"]?["version"].text ?? "未提供")
                    LabeledContent("进程 PID", value: store.data["kernel"]?["pid"].int.map(String.init) ?? "未提供")
                    LabeledContent("启动于", value: MihomoFormat.date(store.data["kernel"]?["startedAt"].number))
                    MihomoKernelUptimeView(state: store.data["kernel"] ?? .null, active: phase == .active && action == nil && !restartConfirmation, labeled: true)
                    LabeledContent("当前配置", value: store.profiles.first(where: \.active)?.name ?? "未提供")
                }.font(.subheadline).mihomoCard()
                ForEach(["start", "restart", "stop"], id: \.self) { command in
                    Button(MihomoAction.kernel(command).title) {
                        if command == "restart" { restartConfirmation = true }
                        else { action = .kernel(command) }
                    }
                        .buttonStyle(HakoActionButtonStyle(destructive: command != "start")).disabled(store.busy)
                }
                Button("重新加载已保存配置") {
                    if let current = store.profiles.first(where: \.active) { action = .apply(current, refresh: false) }
                }.buttonStyle(HakoActionButtonStyle(primary: false)).disabled(store.busy || store.profiles.first(where: \.active) == nil)
                Button("刷新状态") { Task { await store.refresh(.more) } }.buttonStyle(HakoActionButtonStyle(primary: false)).disabled(store.loading || store.busy)
                Text("内核进程操作使用 Control API。启动或重启后同时回查控制服务状态及 Clash API 可达性，不将请求已接收当作运行成功。")
                    .font(.footnote).foregroundStyle(.secondary)
                if let error = store.operationError { MihomoNotice(text: error, error: true) }
                if let message = store.message { MihomoNotice(text: message) }
                MihomoErrorBanner(store: store, tab: .more)
            }.padding(20)
        }
        .sheet(item: $action) { MihomoActionSheet(store: store, action: $0, tab: .more) }
        .mihomoRestartConfirmation(store: store, isPresented: $restartConfirmation, tab: .more)
        .onChange(of: store.connection?.id) { _, _ in restartConfirmation = false }
        .task(id: phase) { if phase == .active { await store.refresh(.more) } }
    }
}

struct MihomoCacheView: View {
    @ObservedObject var store: MihomoStore
    @State private var action: MihomoAction?
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("API 不提供缓存条目列表；清理后仅确认服务端接收请求，不显示虚构的清理数量。")
                    .font(.footnote).foregroundStyle(.secondary)
                Button("清理 DNS 缓存") { action = .flush("dns") }.buttonStyle(HakoActionButtonStyle(destructive: true)).disabled(store.busy)
                Button("清理 Fake-IP 缓存") { action = .flush("fakeip") }.buttonStyle(HakoActionButtonStyle(destructive: true)).disabled(store.busy)
                if let error = store.operationError { MihomoNotice(text: error, error: true) }
                if let message = store.message { MihomoNotice(text: message) }
            }.padding(20)
        }.sheet(item: $action) { MihomoActionSheet(store: store, action: $0, tab: .more) }
    }
}
