import SwiftUI

struct WorkshopPushStatus: Decodable, Equatable {
    let enabled: Bool
    let configured: Bool
    let registered: Bool
}

struct WorkshopPushSettings: View {
    @ObservedObject var store: WorkshopStore
    @State private var status: WorkshopPushStatus?
    @State private var busy = false
    @State private var error: String?
    var body: some View {
        Section {
            Toggle("后台任务通知", isOn: Binding(get: { status?.enabled == true }, set: { enabled in
                Task { await update(enabled) }
            })).disabled(busy || status == nil || status?.configured != true)
            if busy { ProgressView("正在同步通知设置") }
            if let status, !status.configured { Text("此电脑尚未配置工坊 APNs 推送凭据。").foregroundStyle(.secondary) }
            if let error { Text(error).foregroundStyle(.red) }
            if status == nil && !busy { Button("重新读取通知设置") { Task { await load() } }.disabled(store.selectedAgent == nil) }
        } header: { Text("当前电脑通知") } footer: {
            Text("由电脑直接发送任务完成、失败及需要回答的通知，无需 Sora。每台手机独立设置；手机断开工坊后仍可接收，电脑需要能够访问 Apple 推送服务。通知包含会话名和简短摘要。")
        }.task(id: store.selectedAgentID) { await load() }
    }
    private func load() async {
        status = nil; error = nil
        guard let agent = store.selectedAgent else { return }
        busy = true
        defer { busy = false }
        do {
            let result = try await WorkshopPushRegistration.status(store: store, agent: agent)
            if store.selectedAgentID == agent.id { status = result }
        } catch is CancellationError { }
        catch { self.error = "无法读取电脑的通知设置，请检查工坊连接。" }
    }
    private func update(_ enabled: Bool) async {
        guard !busy, let agent = store.selectedAgent else { return }
        busy = true; error = nil
        defer { busy = false }
        do {
            let result = try await WorkshopPushRegistration.update(store: store, agent: agent, enabled: enabled)
            if store.selectedAgentID == agent.id { status = result }
        } catch is CancellationError { }
        catch { self.error = "通知设置未保存，请检查系统通知权限与电脑连接。" }
    }
}
