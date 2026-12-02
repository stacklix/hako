import SwiftUI

struct ArcaneComposeRedeployRow: View {
    @ObservedObject var store: ArcaneStore
    let enabled: Bool
    let running: Bool
    let open: () -> Void

    var body: some View {
        Button(role: .destructive, action: open) {
            ArcaneActionProgressLabel(title: "重新部署", systemImage: "arrow.triangle.2.circlepath", running: running, progressTitle: "重新部署中…")
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(ArcaneActionButtonStyle(destructive: true))
        .disabled(!enabled || store.fileSaveBlockReason != nil)
        .arcaneRowSeparators()
        .listRowSeparator(.visible, edges: .bottom)
    }
}

// Confirmation only: successful submission immediately closes the dialog.
// The store owns the operation; its corresponding page button owns the spinner.
struct ArcaneComposeDeploymentConfirmation: View {
    @ObservedObject var store: ArcaneStore
    let agent: ArcaneEnvironment
    let details: ArcaneContainerDetails
    let close: () -> Void
    @State private var target: ArcaneComposeTarget?
    @State private var loading = true
    @State private var error: String?
    @State private var pull = false
    @State private var submitting = false

    var body: some View {
        ArcaneManagementDialog {
            VStack(alignment: .leading, spacing: 16) {
                Text("重新部署？").font(.headline).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                Text("\(agent.displayName) / \(details.project ?? "未知项目")")
                    .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity).multilineTextAlignment(.center)
                if let error { Text(error).font(.footnote).foregroundStyle(.orange) }
                else {
                    Text("应用最新 Compose 配置，影响整个项目，服务可能短暂中断。")
                        .font(.subheadline).foregroundStyle(.secondary)
                    if let target {
                        Text("影响容器：" + (target.affectedContainers.isEmpty ? "项目中的服务" : target.affectedContainers.joined(separator: "、")))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if loading { ProgressView("正在核对部署目标…").font(.subheadline) }
                Toggle("重新拉取镜像", isOn: $pull).toggleStyle(ArcaneComposeCheckboxStyle())
                    .disabled(loading || target == nil || submitting)
                Text(pull ? "先拉取镜像，再部署。" : "默认使用本地镜像，不重新拉取。")
                    .font(.caption).foregroundStyle(.secondary)
                if error != nil {
                    Button("重新读取目标") { Task { await load() } }.font(.subheadline).disabled(loading || submitting)
                }
                HStack(spacing: 12) {
                    Button("取消", action: close).buttonStyle(HakoActionButtonStyle(primary: false)).disabled(submitting)
                    Button("重新部署", role: .destructive, action: deploy)
                        .buttonStyle(HakoActionButtonStyle(destructive: true))
                        .disabled(loading || target == nil || submitting || store.fileSaveBlockReason != nil)
                }
            }
        }
        .interactiveDismissDisabled(submitting)
        .task { await load() }
    }

    private func load() async {
        guard !submitting else { return }
        loading = true; error = nil; target = nil
        defer { loading = false }
        do {
            let value = try await store.client().composeTarget(agent, container: details)
            try Task.checkCancellation()
            target = value
        } catch is CancellationError { }
        catch { self.error = (error as? ArcaneFailure)?.message ?? "无法核对 Compose 项目。" }
    }

    private func deploy() {
        guard !submitting, !loading, let target else { return }
        submitting = true
        if store.startComposeDeployment(target, pull: pull) != nil { close() }
        else { submitting = false; error = store.operationMessage ?? "未能提交部署，请重新核对目标。" }
    }
}

private struct ArcaneComposeCheckboxStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 10) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .font(.body).foregroundStyle(configuration.isOn ? Color.accentColor : Color.secondary)
                configuration.label.foregroundStyle(.primary)
                Spacer(minLength: 0)
            }.frame(minHeight: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "已勾选" : "未勾选")
    }
}

struct ArcaneContainerActionConfirmation: View {
    @ObservedObject var store: ArcaneStore
    let agent: ArcaneEnvironment
    let session: ArcaneContainerConfirmationSession
    let close: () -> Void
    @State private var submitting = false
    @State private var error: String?

    private var title: String {
        session.action == .redeploy ? (session.source == .imageUpdate ? "更新并重启" : "重新部署") : session.action.title
    }
    private var destructive: Bool { session.action == .stop || session.action == .redeploy }
    private var message: String {
        if session.action == .redeploy {
            return session.container.project == nil
                ? "拉取最新镜像并重建此容器，服务会短暂中断。"
                : "拉取最新镜像，依据 Compose 配置更新此服务；关联副本也可能重建，服务会短暂中断。"
        }
        if session.action == .stop {
            return session.container.hostConfig?.autoRemove == true
                ? "停止后服务将中断。此容器启用了自动移除，Docker 可能删除容器及其匿名卷。"
                : "停止后服务将中断，数据卷保留。"
        }
        return "按现有配置重启容器，服务会短暂中断。"
    }

    var body: some View {
        ArcaneManagementDialog {
            VStack(alignment: .leading, spacing: 16) {
                Text(title + "？").font(.headline).frame(maxWidth: .infinity).accessibilityAddTraits(.isHeader)
                Text("\(agent.displayName) / \(session.container.displayName)")
                    .font(.subheadline.weight(.medium)).frame(maxWidth: .infinity).multilineTextAlignment(.center)
                Text(error ?? message).font(.subheadline).foregroundStyle(error == nil ? Color.secondary : Color.orange)
                HStack(spacing: 12) {
                    Button("取消", action: close).buttonStyle(HakoActionButtonStyle(primary: false)).disabled(submitting)
                    Button(title, role: destructive ? .destructive : nil, action: perform)
                        .buttonStyle(HakoActionButtonStyle(destructive: destructive))
                        .disabled(submitting || store.fileSaveBlockReason != nil || session.container.blockedReason(for: session.action) != nil)
                }
            }
        }
        .interactiveDismissDisabled(submitting)
    }

    private func perform() {
        guard !submitting else { return }
        submitting = true
        if store.start(session.action, container: session.container, environment: agent, source: session.source) != nil { close() }
        else { submitting = false; error = store.operationMessage ?? "未能提交操作，请核对容器状态。" }
    }
}

private struct ArcaneManagementDialog<Content: View>: View {
    let content: Content
    init(@ViewBuilder content: () -> Content) { self.content = content() }
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            // Prefer the content's natural height. Only use a flexible scroll
            // view when the available height cannot contain the whole dialog.
            ViewThatFits(in: .vertical) {
                content.padding(22)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollView { content.padding(22) }
                    .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxWidth: 350)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
            .padding(24)
            .accessibilityAddTraits(.isModal)
        }.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
