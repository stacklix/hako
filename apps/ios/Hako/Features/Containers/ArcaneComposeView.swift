import SwiftUI

struct ArcaneComposeRedeployRow: View {
    @ObservedObject var store: ArcaneStore
    let agent: ArcaneEnvironment
    let details: ArcaneContainerDetails
    let enabled: Bool
    @State private var target: ArcaneComposeTarget?
    @State private var loading = false
    @State private var error: String?
    @State private var pull = false

    var body: some View {
        Group {
            Button { prepare() } label: {
                HStack {
                    Label("重新部署", systemImage: "arrow.triangle.2.circlepath")
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(!enabled || loading || store.fileSaveBlockReason != nil)
            .arcaneRowSeparators()
            .listRowSeparator(.visible, edges: .bottom)
            if loading { ProgressView("正在核对目标项目及影响范围…").arcaneRowSeparators() }
            if let error { Text(error).font(.footnote).foregroundStyle(.orange).arcaneRowSeparators() }
            if let message = store.operationMessage { Text(message).font(.footnote).arcaneRowSeparators() }
        }
        .sheet(item: $target) { value in
            SettingsSheet(title: "重新部署") {
                Form {
                    Section("部署目标") {
                        LabeledContent("Agent", value: value.agent.displayName).arcaneRowSeparators()
                        LabeledContent("Agent ID", value: value.agent.id).font(.caption).arcaneRowSeparators()
                        LabeledContent("项目", value: value.project.name).arcaneRowSeparators()
                        LabeledContent("目录", value: value.project.path ?? value.container.composeInfo?.workingDir ?? "Arcane 项目目录").arcaneRowSeparators()
                    }
                    Section {
                        LabeledContent("部署范围", value: "整个 Compose 项目").arcaneRowSeparators()
                        ForEach(value.affectedContainers, id: \.self) { Text($0).font(.body.monospaced()).arcaneRowSeparators() }
                    } header: { Text("影响范围") } footer: {
                        Text("应用服务器上最新 Compose 配置，包括新增服务和副本，可能创建或重建容器，服务会短暂中断。不会删除孤立容器或重建数据卷。")
                    }
                    Section {
                        Toggle("拉取镜像后部署", isOn: $pull).arcaneRowSeparators()
                    } header: { Text("镜像") } footer: {
                        Text(pull ? "先拉取项目镜像，再应用最新 Compose 配置。" : "只使用本地已有镜像；缺少镜像时会失败，不会自动拉取。").font(.footnote).arcaneRowSeparators()
                    }
                    Section {
                        Button(pull ? "拉取镜像后部署" : "重新部署") { store.startComposeDeployment(value, pull: pull); target = nil }
                            .buttonStyle(HakoActionButtonStyle()).disabled(store.fileSaveBlockReason != nil).arcaneRowSeparators()
                    }
                }
            }
        }
    }

    private func prepare() {
        guard enabled, !loading, store.fileSaveBlockReason == nil else { return }
        loading = true; error = nil; pull = false
        Task {
            defer { loading = false }
            do { target = try await store.client().composeTarget(agent, container: details) }
            catch { self.error = (error as? ArcaneFailure)?.message ?? "无法核对 Compose 项目。" }
        }
    }
}
