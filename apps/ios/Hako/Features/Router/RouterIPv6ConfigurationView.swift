import SwiftUI

struct RouterIPv6WANSelection: Identifiable {
    let id: Int
    let original: RouterJSON
}

struct RouterIPv6ConfigurationView: View {
    @ObservedObject var store: RouterStore
    let selection: RouterIPv6WANSelection
    @Environment(\.dismiss) private var dismiss
    @State private var draft: RouterIPv6WANDraft
    @State private var saving = false
    @State private var error: String?
    private let baseline: RouterIPv6WANDraft

    init(store: RouterStore, selection: RouterIPv6WANSelection) {
        self.store = store; self.selection = selection
        let value = RouterIPv6WANDraft(data: selection.original, index: selection.id)
        _draft = State(initialValue: value); baseline = value
    }
    private var editable: Bool {
        store.canEdit(.internet) && store.snapshot?.routerMode == true && !saving &&
            RouterIPv6WANDraft.unavailableReason(store.value(.internet), index: selection.id) == nil
    }
    var body: some View {
        SettingsSheet(title: "WAN \(selection.id) · IPv6 设置", hasChanges: draft != baseline,
                      isBusy: saving || store.busy, saveEnabled: editable && draft != baseline,
                      onSave: save, saveInProgress: saving) {
            Form {
                Section {
                    Picker("上网方式", selection: Binding(get: { draft.mode }, set: selectMode)) {
                        ForEach(RouterIPv6WANDraft.Mode.allCases) { mode in
                            if mode != .bridge || RouterIPv6.additionalWANStatusNames(selection.original).isEmpty {
                                Text(mode.title).tag(mode)
                            }
                        }
                    }
                    if draft.mode == .pppoe {
                        Toggle("复用 IPv4 拨号链路", isOn: $draft.shareIPv4)
                            .disabled(selection.original["network"][draft.key("wan_status")]["proto"].text != "pppoe")
                        if !draft.shareIPv4 {
                            HakoFormTextInput(title: "拨号账号", placeholder: "运营商提供的账号", text: $draft.username)
                            RouterIPv6PasswordRow(text: $draft.password)
                        }
                    }
                }
                if draft.mode == .pppoe || draft.mode == .dhcp {
                    Section("地址与前缀") {
                        Picker("地址获取协议", selection: $draft.ipConfig) {
                            Text("自动").tag("auto"); Text("DHCPv6").tag("dhcpv6"); Text("SLAAC").tag("slaac")
                            if draft.mode == .pppoe { Text("固定地址").tag("static") }
                        }
                        if draft.ipConfig == "static" {
                            HakoFormTextInput(title: "IPv6 地址", placeholder: "运营商提供的地址", text: $draft.address)
                        } else {
                            Toggle("前缀授权（DHCPv6-PD）", isOn: $draft.pd)
                            Text("从上游获取前缀，供局域网设备使用。关闭后需核对 LAN 的地址前缀配置。")
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                    }
                }
                if draft.mode == .fixed {
                    Section("静态地址") {
                        HakoFormTextInput(title: "IPv6 地址", placeholder: "运营商提供的地址", text: $draft.address)
                        RouterFact(title: "前缀长度", value: "64（固件固定）")
                        HakoFormTextInput(title: "IPv6 网关", placeholder: "运营商提供的网关", text: $draft.gateway)
                    }
                }
                if draft.mode != .bridge {
                    Section("DNS") {
                        if draft.mode != .fixed { Toggle("自动获取 DNS", isOn: $draft.automaticDNS) }
                        if draft.mode == .fixed || !draft.automaticDNS {
                            HakoFormTextInput(title: "主 DNS", placeholder: "IPv6 DNS 地址", text: $draft.primaryDNS)
                            HakoFormTextInput(title: "备用 DNS（可选）", placeholder: "IPv6 DNS 地址", text: $draft.secondaryDNS)
                        }
                    }
                }
                Section {
                    Text(draft.mode == .bridge ? "桥接模式由上游提供 IPv6，LAN 地址分配由上游管理。保存可能使现有 IPv6 连接暂时中断。" : "右上角保存后生效，并重新读取配置核对。IPv6 连接可能暂时中断。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                if let error { Section { Text(error).font(.footnote).foregroundStyle(.orange) } }
                if !store.canEdit(.internet) {
                    Section { Button("刷新并核对状态") { Task { await store.refresh([.internet]) } }.disabled(store.busy) }
                }
            }
            .allowsHitTesting(!saving && !store.busy)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
        }
    }
    private func selectMode(_ mode: RouterIPv6WANDraft.Mode) {
        var fields = selection.original.object, config = selection.original["protocol"].object
        config[draft.key("wanv6")] = .object(["wan_type": .string(mode.rawValue)])
        fields["protocol"] = .object(config)
        draft = RouterIPv6WANDraft(data: .object(fields), index: selection.id)
    }
    private func save() {
        guard editable, draft != baseline else { return }
        do {
            _ = try draft.sections(current: selection.original)
            let change = draft.change(original: selection.original)
            saving = true; error = nil
            Task {
                defer { saving = false }
                do { try await store.apply(change); dismiss() }
                catch { self.error = error.localizedDescription }
            }
        } catch { self.error = error.localizedDescription }
    }
}

private struct RouterIPv6PasswordRow: View {
    @Binding var text: String
    @FocusState private var focused: Bool
    @Environment(\.isEnabled) private var enabled
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("拨号密码").font(.subheadline).foregroundStyle(.secondary)
            SecureField("运营商提供的密码", text: $text).focused($focused).accessibilityLabel("拨号密码")
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 8)
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { if enabled { focused = true } })
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .onChange(of: enabled) { _, value in if !value { focused = false } }
    }
}
