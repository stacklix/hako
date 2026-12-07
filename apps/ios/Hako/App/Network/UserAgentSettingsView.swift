import SwiftUI

struct UserAgentSettingsView: View {
    private struct Editor: Identifiable { let id = UUID(); let rule: HakoHTTPUserAgent.Rule? }
    @State private var rules: [HakoHTTPUserAgent.Rule] = []
    @State private var initial: [HakoHTTPUserAgent.Rule]?
    @State private var editor: Editor?
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        SettingsSheet(title: "域名 User-Agent", hasChanges: initial.map { rules != $0 } ?? false, saveEnabled: initial != nil, onSave: {
            do { try HakoHTTPUserAgent.save(rules); dismiss() } catch { self.error = error.localizedDescription }
        }) {
            Form {
                if let error { Text(error).font(.footnote).foregroundStyle(.red).hakoFormRow() }
                Section {
                    ForEach(rules) { rule in
                        Button { editor = Editor(rule: rule) } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                Text(rule.domain).foregroundStyle(.primary)
                                Text(rule.userAgent).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }.hakoFormRow()
                    }.onDelete { rules.remove(atOffsets: $0) }
                    if initial != nil {
                        Button { editor = Editor(rule: nil) } label: { Label("添加域名", systemImage: "plus") }.hakoFormRow()
                    }
                    if rules.isEmpty, initial != nil { Text("尚未配置域名规则").foregroundStyle(.secondary).hakoFormRow() }
                } header: { Text("域名规则") } footer: {
                    Text("按完整域名匹配，忽略大小写和端口，不包含其他子域名。子应用单独设置的 User-Agent 优先，其次使用域名规则；未配置时使用原有默认值。内置浏览器按主页面域名匹配，页面资源共用该 UA。保存后对新请求立即生效。左滑可删除规则。")
                }
            }.scrollContentBackground(.hidden).background(HakoStyle.background)
                .task {
                    guard initial == nil else { return }
                    do { let saved = try HakoHTTPUserAgent.load(); rules = saved; initial = saved }
                    catch { self.error = "无法读取原有域名规则：" + error.localizedDescription }
                }
                .sheet(item: $editor) { selected in
                    DomainUserAgentEditor(initial: selected.rule, otherDomains: Set(rules.filter { $0.domain != selected.rule?.domain }.map(\.domain))) { updated in
                        rules.removeAll { $0.domain == selected.rule?.domain }
                        rules.append(updated); rules.sort { $0.domain < $1.domain }
                    }
                }
        }
    }
}

private struct DomainUserAgentEditor: View {
    let initial: HakoHTTPUserAgent.Rule?
    let otherDomains: Set<String>
    let apply: (HakoHTTPUserAgent.Rule) -> Void
    @State private var domain: String
    @State private var userAgent: String
    @Environment(\.dismiss) private var dismiss
    init(initial: HakoHTTPUserAgent.Rule?, otherDomains: Set<String>, apply: @escaping (HakoHTTPUserAgent.Rule) -> Void) {
        self.initial = initial; self.otherDomains = otherDomains; self.apply = apply
        _domain = State(initialValue: initial?.domain ?? "")
        _userAgent = State(initialValue: initial?.userAgent ?? "")
    }
    private var validated: Result<HakoHTTPUserAgent.Rule, Error> {
        Result {
            let rule = try HakoHTTPUserAgent.validated([.init(domain: domain, userAgent: userAgent)])[0]
            guard !otherDomains.contains(rule.domain) else { throw HakoHTTPUserAgent.InvalidValue.duplicate }
            return rule
        }
    }
    private var ready: Bool { if case .success = validated { return true }; return false }
    var body: some View {
        SettingsSheet(title: initial == nil ? "添加域名" : "编辑域名", hasChanges: domain != (initial?.domain ?? "") || userAgent != (initial?.userAgent ?? ""), saveEnabled: ready, onSave: {
            if case .success(let rule) = validated { apply(rule); dismiss() }
        }) {
            Form {
                Section {
                    HakoFormTextInput(title: "域名", placeholder: "api.example.com", text: $domain, keyboard: .URL, lineLimit: 1...3)
                    HakoFormTextInput(title: "User-Agent", placeholder: "例如 Hako/{app_version} (iOS)", text: $userAgent, keyboard: .asciiCapable, lineLimit: 1...6)
                    if ready {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("实际发送").font(.subheadline).foregroundStyle(.secondary)
                            Text(HakoHTTPUserAgent.expanded(userAgent.trimmingCharacters(in: .whitespaces))).textSelection(.enabled)
                        }.hakoFormRow()
                    }
                } footer: { Text("域名只填写主机名，不包含协议、端口、路径或通配符。User-Agent 支持 {app_version} 变量，发送时替换为当前 App 版本，升级后自动更新。") }
                if !domain.isEmpty || !userAgent.isEmpty, case .failure(let error) = validated {
                    Text(error.localizedDescription).font(.footnote).foregroundStyle(.red).hakoFormRow()
                }
            }.scrollContentBackground(.hidden).background(HakoStyle.background)
                .background { HakoFormKeyboardDismissal() }
        }
    }
}
