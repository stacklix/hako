import SwiftUI

struct HakoRouteAuthenticationFields: View {
    @Binding var enabled: Bool?
    let appID: String
    @State private var status = "正在读取…"
    var body: some View {
        Group {
            Toggle("路由认证", isOn: Binding(get: { enabled == true }, set: { enabled = $0 }))
            if enabled == true {
                LabeledContent("App ID", value: appID)
                LabeledContent("App Token", value: status)
                Text("由主应用统一管理，在 Caddy 页面生成并应用。仅发送到当前公网地址。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in refresh() }
    }
    private func refresh() {
        do { status = try HakoRouteTokens.shared.read(appID) == nil ? "未配置" : "已配置" }
        catch { status = error.localizedDescription }
    }
}
