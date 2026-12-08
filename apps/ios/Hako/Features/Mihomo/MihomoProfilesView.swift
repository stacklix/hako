import SwiftUI

struct MihomoProfilesView: View {
    @ObservedObject var store: MihomoStore
    @State private var detail: MihomoProfile?
    @State private var intervalProfile: MihomoProfile?
    @State private var importing = false
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("基础配置").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("导入 ›") { importing = true }.font(.caption).disabled(store.busy)
            }
            ForEach(store.profiles.filter { !$0.layer }) { profile in
                VStack(alignment: .leading, spacing: 16) {
                    if profile.remote {
                        MihomoSubscriptionQuota(store: store, profile: profile, showsName: true, onOpenProfile: { detail = profile })
                    } else {
                        MihomoMenuRow(title: profile.name, detail: profile.active ? "使用中 · \(profile.raw["type"].text)" : "未应用 · \(profile.raw["type"].text)") { detail = profile }
                    }
                    Text("更新于 " + MihomoFormat.date(profile.raw["updatedAt"].number)).font(.caption).foregroundStyle(.secondary)
                    Button { intervalProfile = profile } label: {
                        HStack {
                            Text("自动更新").foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            Text(profile.intervalText)
                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                        }.font(.caption).frame(maxWidth: .infinity, minHeight: 32).contentShape(Rectangle())
                    }.buttonStyle(.plain).disabled(store.busy)
                    MihomoProfileActions(store: store, profile: profile)
                }.mihomoCard()
            }
            Text("合并配置与脚本").font(.headline)
            let layers = store.profiles.filter(\.layer)
            VStack(spacing: 12) {
                ForEach(layers) { profile in
                    MihomoMenuRow(title: profile.name,
                        detail: profile.participates(in: store.profiles.first(where: \.active)?.id) ? "参与当前配置合成" : profile.enabled ? "已启用 · 不属于当前基础配置" : "已禁用") { detail = profile }
                    if profile.id != layers.last?.id { Divider() }
                }
                if layers.isEmpty {
                    Text(store.data["profiles"] == nil ? "合并配置与脚本尚未读取" : "暂无合并配置或脚本")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }.mihomoCard()
            if store.data["profiles"] == nil {
                MihomoNotice(text: store.loading ? "正在读取订阅与配置…" : "订阅列表尚未成功读取，请重新读取；当前无法判断服务端是否存在订阅。")
                Button("重新读取订阅") { Task { await store.refresh(.subscriptions) } }
                    .buttonStyle(HakoActionButtonStyle()).disabled(store.loading || store.busy)
            } else if store.profiles.isEmpty { MihomoNotice(text: "配置管理服务返回了空列表，当前实例没有已保存的配置。") }
            Text("仅更新只下载保存；应用配置会合成、校验并重启内核。配额与到期信息来自上次订阅响应，缺失时不会推算。")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .sheet(item: $detail) { MihomoProfileDetail(store: store, profile: $0) }
        .sheet(item: $intervalProfile) { MihomoIntervalView(store: store, profile: $0) }
        .sheet(isPresented: $importing) { MihomoImportView(store: store) }
    }
}

struct MihomoProfileActions: View {
    @ObservedObject var store: MihomoStore
    let profile: MihomoProfile
    @State private var action: MihomoAction?
    var body: some View {
        VStack(spacing: 12) {
            if profile.remote {
                HStack(spacing: 12) {
                    Button("仅更新") { Task { _ = await store.perform(.refresh(profile), tab: .subscriptions) } }
                        .buttonStyle(HakoActionButtonStyle(primary: false))
                    Button("更新并应用") { action = .apply(profile, refresh: true) }.buttonStyle(HakoActionButtonStyle())
                }
            }
            Button("应用已保存配置") { action = .apply(profile, refresh: false) }.buttonStyle(HakoActionButtonStyle(primary: !profile.remote))
        }.disabled(store.busy).sheet(item: $action) { MihomoActionSheet(store: store, action: $0, tab: .subscriptions) }
    }
}

struct MihomoProfileDetail: View {
    @ObservedObject var store: MihomoStore
    let profile: MihomoProfile
    @State private var interval = false
    @State private var layerContent: String?
    @State private var error: String?
    @Environment(\.scenePhase) private var phase
    private var current: MihomoProfile { store.profiles.first { $0.id == profile.id } ?? profile }
    var body: some View {
        SettingsSheet(title: current.name) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 12) {
                        LabeledContent("类型", value: current.raw["type"].text)
                        LabeledContent("状态", value: current.layer ? (current.participates(in: store.profiles.first(where: \.active)?.id) ? "参与当前合成" : current.enabled ? "启用" : "禁用") : current.active ? "使用中" : "未应用")
                        if !current.raw["baseProfileId"].text.isEmpty {
                            LabeledContent("所属基础配置", value: store.profiles.first { $0.id == current.raw["baseProfileId"].text }?.name ?? "未找到")
                        }
                        if !current.raw["managedBy"].text.isEmpty { LabeledContent("管理方式", value: current.raw["managedBy"].text) }
                        if !current.raw["editorStatus"].text.isEmpty { LabeledContent("编辑状态", value: current.raw["editorStatus"].text) }
                        LabeledContent("更新于", value: MihomoFormat.date(current.raw["updatedAt"].number))
                    }.font(.subheadline).mihomoCard()
                    if current.remote {
                        VStack(alignment: .leading, spacing: 14) {
                            MihomoField(title: "订阅原始地址", text: .constant(current.raw["url"].text), sensitive: true)
                            MihomoSubscriptionQuota(store: store, profile: current)
                            MihomoMenuRow(title: "自动更新", detail: current.intervalText) { interval = true }
                        }.mihomoCard()
                    }
                    if current.layer {
                        if let layerContent {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("已保存的覆盖层内容（只读）")
                                    .font(.subheadline).foregroundStyle(.secondary)
                                Text(verbatim: layerContent)
                                    .font(.system(.footnote, design: .monospaced))
                                    .textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }.mihomoCard()
                        }
                        if let error { MihomoNotice(text: error, error: true) }
                        Text("远程订阅与本地修改分开保存。覆盖层的 active=false 仅表示它不是基础配置，是否参与合成由 enabled 和所属基础配置决定。")
                            .font(.footnote).foregroundStyle(.secondary)
                    } else { MihomoProfileActions(store: store, profile: current) }
                    if let message = store.message { MihomoNotice(text: message) }
                    if let error = store.operationError { MihomoNotice(text: error, error: true) }
                }.padding(20)
            }.background(MihomoStyle.background)
        }
        .sheet(isPresented: $interval) { MihomoIntervalView(store: store, profile: current) }
        .task(id: phase) {
            guard phase == .active, current.layer else { return }
            do {
                let operation = try await store.operation()
                let value = try await operation.call(.control, ["profiles", profile.id])
                guard case .string(let content) = value["content"] else { throw MihomoFailure(message: "覆盖层内容格式无效。") }
                layerContent = content
            } catch is CancellationError { } catch { self.error = error.localizedDescription }
        }
    }
}

struct MihomoImportView: View {
    @ObservedObject var store: MihomoStore
    @State private var name = ""
    @State private var url = ""
    @State private var attempted = false
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SettingsSheet(title: "添加订阅", hasChanges: !name.isEmpty || !url.isEmpty, isBusy: store.busy,
                      saveEnabled: !name.isEmpty && !url.isEmpty && !attempted, onSave: save, saveAccessibilityLabel: "添加远程订阅") {
            Form {
                Section {
                    MihomoField(title: "名称", text: $name)
                    MihomoField(title: "订阅地址", text: $url, sensitive: true)
                } footer: { Text("由配置管理服务下载并保存完整配置；添加后保留当前运行配置。地址默认隐藏，不进入日志。") }
                if let error = store.operationError, attempted { Section { MihomoNotice(text: error, error: true) } }
            }.disabled(store.busy)
        }
        .onChange(of: name) { _, _ in attempted = false }.onChange(of: url) { _, _ in attempted = false }
    }
    private func save() {
        attempted = true
        Task { if await store.perform(.importProfile(name: name, url: url), tab: .subscriptions) { dismiss() } }
    }
}

struct MihomoIntervalView: View {
    @ObservedObject var store: MihomoStore
    let profile: MihomoProfile
    @State private var minutes: Int
    @State private var attempted = false
    @Environment(\.dismiss) private var dismiss
    init(store: MihomoStore, profile: MihomoProfile) { self.store = store; self.profile = profile; _minutes = State(initialValue: profile.interval ?? 0) }
    var body: some View {
        SettingsSheet(title: "自动更新", hasChanges: minutes != (profile.interval ?? 0), isBusy: store.busy,
                      saveEnabled: !attempted, onSave: save) {
            Form {
                Section {
                    Picker("更新周期", selection: $minutes) {
                        Text("关闭").tag(0); Text("1 小时").tag(60); Text("6 小时").tag(360); Text("12 小时").tag(720); Text("24 小时").tag(1440)
                        if let value = profile.interval, ![0, 60, 360, 720, 1440].contains(value) { Text("当前 \(value) 分钟").tag(value) }
                    }.pickerStyle(.inline)
                } footer: { Text("当前状态：\(profile.intervalText)。保存后由服务端执行。启用时，当前配置的定时更新可能同时校验、应用并重启内核；关闭手机页面不会停止服务端计划。") }
                if let error = store.operationError, attempted { Section { MihomoNotice(text: error, error: true) } }
            }.disabled(store.busy)
        }.onChange(of: minutes) { _, _ in attempted = false }
    }
    private func save() {
        attempted = true
        Task { if await store.perform(.interval(profile, minutes), tab: .subscriptions) { dismiss() } }
    }
}
