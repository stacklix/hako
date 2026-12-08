import SwiftUI

struct HakoRouteTokensView: View {
    @State private var definitions: [HakoRouteApplication] = []
    @State private var entries: [String: HakoRouteTokenVault.Entry] = [:]
    @State private var addresses = HakoPublicConnectionVault.State()
    @State private var credentialError: String?
    @State private var addressError: String?
    @State private var pending = false
    @State private var editing: Sheet?
    @State private var removing: Removal?
    @Environment(\.scenePhase) private var phase
    private enum Sheet: Identifiable {
        case address(HakoPublicConnection), application(HakoRouteApplicationGroup)
        var id: String {
            switch self { case .address(let value): "address:" + value.id; case .application(let value): "application:" + value.id }
        }
    }
    private enum Removal {
        case address(HakoPublicConnection), application(HakoRouteApplicationGroup)
        var title: String {
            switch self {
            case .address(let value): "删除公网地址「\(value.name)」？"
            case .application(let value): "删除「\(value.title)」的登记？"
            }
        }
        var message: String {
            switch self {
            case .address: "确认后将移除此公网连接地址。"
            case .application: "将移除该应用的全部 App ID 登记和本机路由 Token。再次使用公网路由认证时需要重新配置。"
            }
        }
    }
    var body: some View {
        SettingsSheet(title: "公网连接管理") {
            Form {
                Section {
                    ForEach(addresses.addresses) { address in
                        HStack(spacing: 12) {
                            Button {
                                do { try HakoRouteTokens.publicConnections.select(address.id); refreshAddresses() }
                                catch { addressError = error.localizedDescription }
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: addresses.selectedID == address.id ? "checkmark.circle.fill" : "circle")
                                    VStack(alignment: .leading, spacing: 5) {
                                        HStack {
                                            Text(address.name).foregroundStyle(.primary)
                                            if addresses.selectedID == address.id { Text("使用中").font(.caption2).foregroundStyle(.secondary) }
                                        }
                                        Text(address.address).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel("使用公网地址 " + address.name)
                            Button { editing = .address(address) } label: { Image(systemName: "pencil").frame(width: 44, height: 44) }
                                .buttonStyle(.borderless).accessibilityLabel("编辑公网地址 " + address.name)
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { removing = .address(address) } label: { Image(systemName: "trash") }
                                .tint(.red).accessibilityLabel("删除公网地址 " + address.name)
                        }
                    }
                    Button("添加公网地址", systemImage: "plus") { editing = .address(HakoPublicConnection()) }
                    if let addressError { Text(addressError).font(.footnote).foregroundStyle(.orange); Button("重新读取公网地址", action: refreshAddresses) }
                } header: { Text("共用公网地址") } footer: {
                    Text("所有使用此入口的子应用共用当前地址。点选即可统一切换，新请求使用切换后的地址。")
                }
                Section {
                    if pending { Label("有凭据更新待完成，请返回对应 Caddy 页面核查并恢复。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                    ForEach(HakoRouteApplicationGroup.groups(definitions)) { group in
                        Button { editing = .application(group) } label: {
                            HStack(spacing: 12) {
                                HakoRouteCredentialIcon(iconAsset: group.iconAsset)
                                VStack(alignment: .leading, spacing: 5) {
                                    Text(group.title).foregroundStyle(.primary)
                                    Text(summary(group)).font(.caption).foregroundStyle(.secondary)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                let missing = group.definitions.filter { $0.requiresToken && entries[$0.id] == nil }.count
                                Text(missing == 0 ? "查看" : "\(missing) 个待配置").font(.caption).foregroundStyle(.secondary)
                                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) { removing = .application(group) } label: { Image(systemName: "trash") }
                                .tint(.red).accessibilityLabel("删除应用登记 " + group.title)
                                .disabled(pending || credentialError != nil)
                        }
                    }
                    if let credentialError { Text(credentialError).foregroundStyle(.orange); Button("重新读取凭据", action: refreshCredentials) }
                    if definitions.isEmpty && credentialError == nil { Text("尚未注册服务").foregroundStyle(.secondary) }
                } header: { Text("应用与服务") } footer: {
                    Text("按子应用合并显示。未关联子应用的 App ID 归入 Caddy。")
                }
            }
        }
        .onAppear { refreshAddresses(); refreshCredentials() }
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in refreshCredentials() }
        .onReceive(NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave)) { _ in refreshAddresses() }
        .onChange(of: phase) { _, value in if value == .active { refreshAddresses(); refreshCredentials() } }
        .sheet(item: $editing) { sheet in
            switch sheet {
            case .address(let value): HakoPublicConnectionEditor(initial: value)
            case .application(let value): HakoRouteApplicationServices(group: value)
            }
        }
        .confirmationDialog(removing?.title ?? "确认删除？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible, presenting: removing) { value in
            Button("确认删除", role: .destructive) {
                removing = nil
                switch value {
                case .address(let address):
                    do { try HakoRouteTokens.publicConnections.remove(address.id); refreshAddresses() }
                    catch { addressError = error.localizedDescription }
                case .application(let group):
                    do { try HakoRouteTokens.shared.removeApplications(Set(group.definitions.map(\.id))); refreshCredentials() }
                    catch { credentialError = error.localizedDescription }
                }
            }
            Button("取消", role: .cancel) { removing = nil }
        } message: { value in Text(value.message) }
    }
    private func summary(_ group: HakoRouteApplicationGroup) -> String {
        let instances = Set(group.definitions.compactMap { $0.child?.instance?.id }).count
        if group.id == "caddy" { return "\(group.definitions.count) 个 App ID · 未关联子应用" }
        return (instances == 0 ? "" : "\(instances) 个实例 · ") + "\(group.definitions.count) 个 App ID"
    }
    private func refreshAddresses() {
        do { addresses = try HakoRouteTokens.publicConnections.snapshot(); addressError = nil }
        catch { addressError = error.localizedDescription }
    }
    private func refreshCredentials() {
        do {
            let definitions = try HakoRouteTokens.shared.definitions()
            let state = try HakoRouteTokens.shared.snapshot()
            self.definitions = definitions; entries = state.entries; pending = state.pending != nil; credentialError = nil
        } catch { entries = [:]; credentialError = error.localizedDescription }
    }
}

private struct HakoPublicConnectionEditor: View {
    let initial: HakoPublicConnection
    @State private var draft: HakoPublicConnection
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    init(initial: HakoPublicConnection) { self.initial = initial; _draft = State(initialValue: initial) }
    var body: some View {
        SettingsSheet(title: "公网地址", hasChanges: draft != initial, saveEnabled: (try? draft.normalized()) != nil, onSave: save) {
            Form {
                Section {
                    HakoFormTextInput(title: "地址名称", placeholder: "例如 常用入口、备用入口", text: $draft.name)
                    HakoFormTextInput(title: "公网地址", placeholder: "https://gateway.example.com", text: $draft.address, keyboard: .URL)
                } footer: { Text("填写共用的 HTTPS 地址，可包含路径。首个地址自动设为当前地址，其他地址保存后可在列表中切换。") }
                if let error { Section { Text(error).foregroundStyle(.orange) } }
            }
        }
    }
    private func save() {
        do { try HakoRouteTokens.publicConnections.save(draft); dismiss() }
        catch { self.error = error.localizedDescription }
    }
}

private struct HakoRouteApplicationServices: View {
    let group: HakoRouteApplicationGroup
    @State private var definitions: [HakoRouteApplication] = []
    @State private var entries: [String: HakoRouteTokenVault.Entry] = [:]
    @State private var editing: HakoRouteApplication?
    @State private var error: String?
    @Environment(\.scenePhase) private var phase
    private var instances: [String] { Set(definitions.map { $0.child?.instance?.id ?? "" }).sorted() }

    var body: some View {
        SettingsSheet(title: "应用服务") {
            Form {
                Section {
                    HStack(spacing: 12) {
                        HakoRouteCredentialIcon(iconAsset: group.iconAsset)
                        VStack(alignment: .leading, spacing: 5) {
                            Text(group.title).font(.title3)
                            Text("\(definitions.count) 个 App ID").font(.caption).foregroundStyle(.secondary)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                }
                ForEach(instances, id: \.self) { instance in
                    let values = definitions.filter { ($0.child?.instance?.id ?? "") == instance }.sorted {
                        if $0.child?.serviceOrder != $1.child?.serviceOrder { return ($0.child?.serviceOrder ?? 0) < ($1.child?.serviceOrder ?? 0) }
                        return $0.id < $1.id
                    }
                    Section {
                        ForEach(values) { definition in
                            Button { editing = definition } label: {
                                HStack(spacing: 10) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(definition.child?.service.name ?? definition.title).foregroundStyle(.primary)
                                        Text(definition.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    }.frame(maxWidth: .infinity, alignment: .leading)
                                    Text(!definition.requiresToken ? "无需 Token" : entries[definition.id] == nil ? "未配置" : "已配置")
                                        .font(.caption).foregroundStyle(.secondary)
                                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                                }.frame(maxWidth: .infinity, minHeight: 44).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        }
                    } header: { Text(values.first?.child?.instance?.name ?? (group.id == "caddy" ? "未关联子应用" : "服务")) }
                }
                if let error { Section { Text(error).foregroundStyle(.orange); Button("重新读取", action: refresh) } }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in refresh() }
        .onChange(of: phase) { _, value in if value == .active { refresh() } }
        .sheet(item: $editing) { HakoRouteCredentialDetail(definition: $0) }
    }
    private func refresh() {
        do {
            definitions = try HakoRouteTokens.shared.definitions().filter { ($0.child?.application.id ?? "caddy") == group.id }
            entries = try HakoRouteTokens.shared.snapshot().entries; error = nil
        } catch { definitions = []; entries = [:]; self.error = error.localizedDescription }
    }
}

private struct HakoRouteCredentialIcon: View {
    let iconAsset: String?
    var body: some View {
        Group {
            if let asset = iconAsset { Image(asset).renderingMode(.template).resizable().scaledToFit() }
            else { Image(systemName: "server.rack").resizable().scaledToFit() }
        }.frame(width: 25, height: 25).foregroundStyle(.primary).accessibilityHidden(true)
    }
}

private struct HakoRouteCredentialDetail: View {
    @State private var definition: HakoRouteApplication
    @State private var entry: HakoRouteTokenVault.Entry?
    @State private var revealed = false
    @State private var error: String?
    @Environment(\.scenePhase) private var phase
    init(definition: HakoRouteApplication) { _definition = State(initialValue: definition) }
    var body: some View {
        SettingsSheet(title: "路由详情") {
            Form {
                Section {
                    HStack {
                        LabeledContent("App ID", value: definition.id).textSelection(.enabled)
                        HakoClipboardCopyButton(text: definition.id, source: "App ID")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    if let child = definition.child {
                        identity("子应用", value: child.application)
                        identity("服务名", value: child.service)
                        if let instance = child.instance { identity("实例名", value: instance) }
                    } else {
                        LabeledContent("注册来源", value: "Caddy")
                        identity("服务名", value: .init(id: definition.id, name: definition.title))
                    }
                } header: { Text("路由信息") }
                Section {
                    if let entry {
                        HStack(alignment: .top, spacing: 8) {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Token").font(.subheadline).foregroundStyle(.secondary)
                                Text(revealed ? entry.token : "••••••••••••••••")
                                    .font(.body.monospaced()).textSelection(.enabled).privacySensitive()
                            }.frame(maxWidth: .infinity, alignment: .leading)
                            Button { revealed.toggle() } label: { Image(systemName: revealed ? "eye.slash" : "eye").frame(width: 44, height: 44) }
                                .buttonStyle(.plain).accessibilityLabel(revealed ? "隐藏 Token" : "显示 Token")
                            HakoClipboardCopyButton(text: entry.token, source: "路由 Token · " + definition.id, sensitive: true)
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                        LabeledContent("更新时间", value: entry.updatedAt.formatted(date: .abbreviated, time: .shortened))
                    } else { LabeledContent("Token", value: definition.requiresToken ? "未配置" : "无需 Token") }
                } header: { Text("访问凭据 · 只读") } footer: {
                    Text("Token 由 Caddy 反向代理更新，此处仅供查看和复制。")
                }
                if let error { Section { Text(error).foregroundStyle(.orange) } }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in refresh() }
        .onChange(of: phase) { _, value in revealed = false; if value == .active { refresh() } }
        .onDisappear { revealed = false }
    }
    private func identity(_ label: String, value: HakoRouteName) -> some View {
        LabeledContent(label) {
            VStack(alignment: .trailing, spacing: 4) {
                Text(value.name)
                Text(value.id).font(.caption.monospaced()).foregroundStyle(.secondary)
            }.textSelection(.enabled)
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
    private func refresh() {
        revealed = false
        do {
            guard let current = try HakoRouteTokens.shared.definitions().first(where: { $0.id == definition.id }) else {
                entry = nil; error = "此 App ID 已注销，请返回应用服务列表。"; return
            }
            definition = current
            entry = try HakoRouteTokens.shared.read(definition.id); error = nil
        }
        catch { entry = nil; self.error = error.localizedDescription }
    }
}
