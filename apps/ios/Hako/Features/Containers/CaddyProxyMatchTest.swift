import SwiftUI

struct CaddyProxyMatchTest: View {
    let site: CaddyProxySite
    @State private var path = "/"
    @State private var service = ""
    @State private var token = ""
    @State private var result: Result?

    private struct Result {
        let allowed: Bool
        let reason: String
        let rule: String?
        let upstream: String?
        let logger: String
    }

    var body: some View {
        SettingsSheet(title: "测试匹配") {
            Form {
                Section {
                    field("请求路径", placeholder: "填写用于测试的请求路径", text: $path)
                    field("X-App-Id", placeholder: "留空时匹配路径", text: $service)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("X-App-Token").font(.subheadline).foregroundStyle(.secondary)
                        SecureField("公开规则可留空", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled()
                            .textContentType(.oneTimeCode)
                            .accessibilityLabel("X-App-Token")
                    }.arcaneRowSeparators()
                } footer: { Text("在当前草稿内模拟，不发送网络请求。路径不含查询参数。") }
                Section {
                    Button("测试匹配", action: test).buttonStyle(HakoActionButtonStyle()).arcaneRowSeparators()
                }
                if let result {
                    Section("匹配结果") {
                        Text(result.allowed ? "匹配通过" : "401 Unauthorized").font(.headline).arcaneRowSeparators()
                        Text(result.reason).font(.footnote).arcaneRowSeparators()
                        if let rule = result.rule { LabeledContent("选中规则", value: rule).arcaneRowSeparators() }
                        if let upstream = result.upstream { Text(upstream).font(.footnote.monospaced()).textSelection(.enabled).arcaneRowSeparators() }
                        Text("日志：" + result.logger + ".log").font(.caption.monospaced()).arcaneRowSeparators()
                        Text("X-App-Id 允许记录，Token 始终过滤。").font(.caption).foregroundStyle(.secondary).arcaneRowSeparators()
                    }
                }
            }
        }
    }

    private func field(_ title: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            TextField(placeholder, text: text).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(title)
        }.arcaneRowSeparators()
    }

    private func test() {
        let headers = ["X-App-Id": service, "X-App-Token": token]
        let selected = site.selectedRule(path: path, headers: headers)
        let allowed = selected?.authorizes(headers: headers) == true
        let reason: String
        if selected == nil { reason = service.isEmpty ? "没有匹配的路径规则。" : "App ID 未知或已停用，不回退到路径规则。" }
        else if !allowed { reason = "已选中规则，但 Token 缺失或不正确，不继续匹配其他规则。" }
        else { reason = service.isEmpty ? "未携带 X-App-Id，按路径选择规则。" : "按 X-App-Id 选择服务，忽略路径路由表。" }
        result = Result(allowed: allowed, reason: reason, rule: selected?.name,
            upstream: allowed ? selected.map { $0.upstream.address + $0.forwardedPath(path) } : nil,
            logger: "hako_s" + site.id + "_access")
    }
}
