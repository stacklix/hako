import SwiftUI

struct GlobalProxyBypassView: View {
    @ObservedObject var store: GlobalProxyStore
    @State private var editor: RuleEditorRequest?
    @State private var error: String?

    var body: some View {
        SettingsSheet(title: "排除规则") {
            Form {
                Section {
                    Label("代理服务器域名始终直连", systemImage: "checkmark.shield")
                        .hakoFormRow()
                    Label("处于内网时，内网 IP 直连", systemImage: "checkmark.shield")
                        .hakoFormRow()
                } header: { Text("内置直连规则") } footer: {
                    Text("内网沿用 Hako 的可信 Wi-Fi 判断，与手动选择的代理入口无关。内网地址包括私有 IPv4、链路本地地址、回环地址及 IPv6 本地地址。")
                }
                Section {
                    ForEach(store.bypass.rules) { rule in
                        Button { editor = .init(rule: rule, editing: true) } label: {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(rule.value).foregroundStyle(.primary)
                                Text(rule.kind.title).font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                        }.hakoFormRow()
                            .swipeActions(allowsFullSwipe: false) {
                                Button(role: .destructive) { remove(rule) } label: { Label("删除", systemImage: "trash") }.tint(.red)
                            }
                    }
                    Button { editor = .init(rule: .init(), editing: false) } label: { Label("添加直连规则", systemImage: "plus") }
                        .hakoFormRow().disabled(store.bypassError != nil || store.bypass.rules.count >= 256)
                } header: { Text("自定义规则 · \(store.bypass.rules.count)") } footer: {
                    Text("匹配的 TCP 和 UDP 请求直接连接目标，其余请求通过代理。域名规则匹配应用使用系统 DNS 时还原的域名；应用自带加密 DNS 时可添加 IP 或网段规则。保存后重新建立转发，现有连接可能中断。")
                }
                if let message = store.bypassError ?? error {
                    Section {
                        Text(message).foregroundStyle(.red).hakoFormRow()
                        if store.bypassError != nil { Button("重新读取规则") { store.loadBypass() }.hakoFormRow() }
                    }
                }
            }
            .sheet(item: $editor) { request in
                GlobalProxyBypassEditor(store: store, rule: request.rule, editing: request.editing)
            }
        }
    }
    private func remove(_ rule: ProxyBypassRule) {
        do { var next = store.bypass; next.rules.removeAll { $0.id == rule.id }; try store.saveBypass(next); error = nil }
        catch { self.error = error.localizedDescription }
    }
}

private struct RuleEditorRequest: Identifiable {
    var id: UUID { rule.id }
    let rule: ProxyBypassRule
    let editing: Bool
}

private struct GlobalProxyBypassEditor: View {
    @ObservedObject var store: GlobalProxyStore
    @State var rule: ProxyBypassRule
    let editing: Bool
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    private var initial: ProxyBypassRule? { store.bypass.rules.first { $0.id == rule.id } }
    var body: some View {
        SettingsSheet(title: editing ? "编辑直连规则" : "添加直连规则", hasChanges: editing ? rule != initial : !rule.value.isEmpty,
            saveEnabled: !rule.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.bypassError == nil, onSave: save) {
            Form {
                Section {
                    Picker("匹配方式", selection: $rule.kind) { ForEach(ProxyBypassKind.allCases) { Text($0.title).tag($0) } }.hakoFormRow()
                    HakoFormTextInput(title: "匹配内容", placeholder: rule.kind.placeholder, text: $rule.value)
                } footer: {
                    Text(rule.kind == .domainSuffix ? "匹配该域名及其所有子域名，例如 example.com 和 api.example.com。" : "不匹配端口或 URL 路径；IP 网段使用 CIDR 格式。")
                }
                if let error { Section { Text(error).foregroundStyle(.red).hakoFormRow() } }
            }
        }
    }
    private func save() {
        do {
            let value = try rule.validated(); var next = store.bypass
            if editing {
                guard let index = next.rules.firstIndex(where: { $0.id == rule.id }) else { throw ProxyFailure("规则已不存在，请重新打开。") }
                next.rules[index] = value
            } else { next.rules.append(value) }
            try store.saveBypass(next); dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
