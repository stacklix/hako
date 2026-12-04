import SwiftUI

struct HakoPublicConnectionFields: View {
    @State private var selected: HakoPublicConnection?
    @State private var error: String?
    var body: some View {
        Group {
            VStack(alignment: .leading, spacing: 6) {
                Text("公网地址").font(.subheadline).foregroundStyle(.secondary)
                Text(selected?.address ?? error ?? "尚未配置共用公网地址").textSelection(.enabled)
                if let selected { Text(selected.name).font(.caption).foregroundStyle(.secondary) }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave)) { _ in refresh() }
    }
    private func refresh() {
        do { selected = try HakoRouteTokens.publicConnections.snapshot().selected; error = nil }
        catch { selected = nil; self.error = error.localizedDescription }
    }
}

struct HakoRouteInstanceIDField: View {
    @Binding var value: String?
    var body: some View {
        HakoFormTextInput(title: "英文实例 ID", placeholder: "例如 home、office", text: Binding(get: { value ?? "" }, set: { value = $0 }), keyboard: .asciiCapable)
    }
}

struct HakoRouteAppIDField: View {
    let identity: HakoRouteIdentity
    var title = "App ID"
    private var appID: String? { (try? identity.validated())?.appID }
    var body: some View {
        HStack(spacing: 8) {
            LabeledContent(title) { Text(appID ?? "请先填写名称和英文实例 ID").font(.caption.monospaced()).textSelection(.enabled) }
            if let appID { HakoClipboardCopyButton(text: appID, source: title) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
}

struct HakoRouteAuthenticationFields: View {
    @Binding var enabled: Bool?
    let appID: String
    var showsAppID = true
    @State private var status = "正在读取…"
    var body: some View {
        Group {
            if showsAppID { LabeledContent("App ID", value: appID).textSelection(.enabled) }
            Toggle("路由认证", isOn: Binding(get: { enabled == true }, set: { enabled = $0 }))
            if enabled == true {
                LabeledContent("App Token", value: status)
                Text("保存后端配置时注册 App ID，无需同时配置 Token。Token 在 Caddy 页面配置并应用后由主应用提供，仅发送到当前公网地址。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .onAppear(perform: refresh)
        .onChange(of: appID) { _, _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in refresh() }
    }
    private func refresh() {
        do { status = try HakoRouteTokens.shared.read(appID) == nil ? "未配置" : "已配置" }
        catch { status = error.localizedDescription }
    }
}
