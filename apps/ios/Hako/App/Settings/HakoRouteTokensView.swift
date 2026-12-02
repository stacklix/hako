import SwiftUI

struct HakoRouteTokensView: View {
    @State private var definitions: [HakoRouteApplication] = []
    @State private var entries: [String: HakoRouteTokenVault.Entry] = [:]
    @State private var revealed: Set<String> = []
    @State private var error: String?
    @State private var pending = false
    @Environment(\.scenePhase) private var phase
    var body: some View {
        SettingsSheet(title: "路由 Token 管理") {
            Form {
                Section {
                    Text("子应用向主应用注册固定 App ID，并通过主应用接口获取 Token。请在 Caddy 反向代理页生成或轮换，成功应用后会自动更新这里。")
                        .font(.footnote).foregroundStyle(.secondary)
                    if pending { Label("有更新待完成，请返回对应 Caddy 页面核查并恢复。", systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                ForEach(definitions) { definition in
                    Section(definition.title) {
                        LabeledContent("App ID", value: definition.id).textSelection(.enabled)
                        if let entry = entries[definition.id] {
                            HStack(alignment: .top) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text("App Token").font(.subheadline).foregroundStyle(.secondary)
                                    Text(revealed.contains(definition.id) ? entry.token : "••••••••••••••••")
                                        .font(.body.monospaced()).textSelection(.enabled).privacySensitive()
                                }.frame(maxWidth: .infinity, alignment: .leading)
                                Button {
                                    if revealed.contains(definition.id) { revealed.remove(definition.id) }
                                    else { revealed.insert(definition.id) }
                                } label: { Image(systemName: revealed.contains(definition.id) ? "eye.slash" : "eye").frame(width: 44, height: 44) }
                                    .buttonStyle(.plain).accessibilityLabel("显示或隐藏 " + definition.title + " App Token")
                                HakoClipboardCopyButton(text: entry.token, source: "路由 Token · " + definition.id, sensitive: true)
                            }
                            LabeledContent("更新时间", value: entry.updatedAt.formatted(date: .abbreviated, time: .shortened))
                        } else { LabeledContent("App Token", value: "未配置") }
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                }
                if let error { Section { Text(error).foregroundStyle(.orange); Button("重新读取", action: refresh) } }
            }
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in refresh() }
        .onChange(of: phase) { _, value in revealed = []; if value == .active { refresh() } }
        .onDisappear { revealed = [] }
    }
    private func refresh() {
        revealed = []
        do {
            let definitions = try HakoRouteTokens.shared.definitions()
            let state = try HakoRouteTokens.shared.snapshot()
            self.definitions = definitions; entries = state.entries; pending = state.pending != nil; error = nil
        } catch { entries = [:]; self.error = error.localizedDescription }
    }
}
