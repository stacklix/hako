import SwiftUI
import UIKit

private struct ApplicationEditorRoute: Identifiable {
    let id = UUID()
    let application: ConsoleApplication?
}

struct ConsoleApplicationsView: View {
    @StateObject private var client = ConsoleApplicationsClient()
    @State private var editor: ApplicationEditorRoute?
    @State private var credential: ConsoleApplicationCredential?
    @State private var pendingCredential: ConsoleApplicationCredential?
    @State private var showingServer = false
    @State private var pendingDetailID: String?
    @State private var createdDetailID: String?
    @State private var showingCreatedDetail = false
    @State private var errorMessage: String?

    var body: some View {
        SettingsSheet(title: "第三方应用", isBusy: client.busy) {
            List {
                Section {
                    Label(client.serverURL.isEmpty ? "尚未配置 Hako 服务器" : client.serverURL, systemImage: "server.rack")
                        .font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                }
                if !client.authenticated {
                    Section {
                        ContentUnavailableView {
                            Label("先登录 Hako 服务器", systemImage: "lock.shield")
                        } description: {
                            Text("使用已登记的本机设备身份登录，即可登记和管理第三方应用。")
                        } actions: {
                            Button("服务器与登录") { showingServer = true }
                        }
                    }
                } else if client.applications.isEmpty && client.loaded {
                    Section {
                        ContentUnavailableView {
                            Label("还没有第三方应用", systemImage: "square.stack.3d.up")
                        } description: {
                            Text("登记应用，统一配置登录方式与金融数据权限。")
                        } actions: {
                            Button("登记应用") { editor = ApplicationEditorRoute(application: nil) }
                                .disabled(client.busy)
                        }
                    }
                } else {
                    Section {
                        ForEach(client.applications) { application in
                            NavigationLink(value: application.id) {
                                HStack(spacing: 12) {
                                    VStack(alignment: .leading, spacing: 5) {
                                        Text(application.name)
                                        Text("\(application.loginMethods) · \(application.origin)")
                                            .font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                    Text(application.enabled ? "已启用" : "已停用")
                                        .font(.caption).foregroundStyle(application.enabled ? .green : .secondary)
                                }.padding(.vertical, 3)
                            }
                        }
                    } header: { Text("已登记的应用") } footer: {
                        Text("应用登记在当前服务器，与网页管理端共用。")
                    }
                }
                if client.busy { Section { ProgressView("正在读取或更新应用…") } }
                if let errorMessage {
                    Section { Text(errorMessage).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationDestination(for: String.self) { id in
                detail(id)
            }
            .navigationDestination(isPresented: $showingCreatedDetail) {
                if let id = createdDetailID { detail(id) }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    if client.authenticated {
                        Button { editor = ApplicationEditorRoute(application: nil) } label: { Image(systemName: "plus") }
                            .accessibilityLabel("登记第三方应用").disabled(client.busy)
                    }
                }
            }
            .refreshable { await refresh() }
        }
        .sheet(item: $editor, onDismiss: {
            if let pending = pendingCredential, pending.context == client.context, client.authenticated { credential = pending }
            pendingCredential = nil
        }) { route in
            ConsoleApplicationEditorView(client: client, application: route.application) { result in
                pendingCredential = result
                pendingDetailID = result.application.id
            }
        }
        .sheet(item: $credential, onDismiss: {
            if let id = pendingDetailID, client.authenticated {
                createdDetailID = id; showingCreatedDetail = true
            }
            pendingDetailID = nil
        }) { value in ConsoleApplicationSecretView(client: client, credential: value) }
        .sheet(isPresented: $showingServer) { ServerSettingsView() }
        .task(id: client.context) {
            pendingDetailID = nil; showingCreatedDetail = false; createdDetailID = nil
            credential = nil; pendingCredential = nil; editor = nil; errorMessage = nil
            await client.restore()
            guard !Task.isCancelled, client.authenticated else { return }
            await refresh()
        }
    }
    private func detail(_ id: String) -> some View {
        ConsoleApplicationDetailView(client: client, applicationID: id,
            edit: { editor = ApplicationEditorRoute(application: $0) },
            showCredential: { credential = $0 })
    }
    @MainActor private func refresh() async {
        errorMessage = nil
        do { try await client.refresh() }
        catch is CancellationError { }
        catch { errorMessage = error.localizedDescription }
    }
}

private struct ConsoleApplicationDetailView: View {
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var client: ConsoleApplicationsClient
    let applicationID: String
    let edit: (ConsoleApplication) -> Void
    let showCredential: (ConsoleApplicationCredential) -> Void
    @State private var errorMessage: String?
    @State private var confirmation: Action?
    @State private var confirmingDeletion = false
    @State private var deletionContext: String?
    @State private var copied = false
    private enum Action { case disable, rotate }
    private var application: ConsoleApplication? { client.applications.first { $0.id == applicationID } }
    var body: some View {
        Form {
            if let application {
                Section("应用信息") {
                    HakoLabeledValue(label: "登记来源", value: application.origin)
                    HakoLabeledValue(label: "Client ID", value: application.id, monospaced: true)
                    Toggle("启用应用", isOn: Binding(get: { application.enabled }, set: { value in
                        if value { Task { await setEnabled(application, true) } }
                        else { confirmation = .disable }
                    })).disabled(client.busy)
                }
                Section("登录方式") {
                    LabeledContent("扫码登录", value: application.qrEnabled ? "已开启" : "未开启")
                    LabeledContent("原生授权", value: application.nativeEnabled ? "已开启" : "未开启")
                    LabeledContent("OIDC 登录", value: application.usesOIDC ? "已开启" : "未开启")
                }
                Section("金融数据权限") {
                    LabeledContent("行情与日历读取", value: "开放").hakoFormRow()
                    LabeledContent("更新交易日历", value: application.calendarWriteEnabled ? "已开启" : "未开启").hakoFormRow()
                    LabeledContent("写入行情与汇率", value: application.marketWriteEnabled ? "已开启" : "未开启").hakoFormRow()
                    LabeledContent("执行金融监控", value: application.financeMonitorEnabled ? "已开启" : "未开启").hakoFormRow()
                }
                Section("数据库权限") {
                    LabeledContent("Sora 数据库只读查询", value: application.databaseReadEnabled ? "已开启" : "未开启").hakoFormRow()
                }
                if let oidc = application.oidc, oidc.enabled {
                    Section("OIDC 接入信息") {
                        HakoLabeledValue(label: "Issuer", value: client.serverURL, monospaced: true)
                        HakoLabeledValue(label: "精确回调地址", value: oidc.redirectURIs.joined(separator: "\n"), monospaced: true)
                        HakoLabeledValue(label: "允许的 scopes", value: oidc.scopes.joined(separator: " "), monospaced: true)
                        HakoLabeledValue(label: "客户端认证方式", value: oidc.authMethod, monospaced: true)
                        LabeledContent("PKCE S256", value: oidc.requirePKCE ? "要求使用" : "可选")
                    }
                }
                Section {
                    Button {
                        HakoClipboard.copy(application.configuration(issuer: client.serverURL))
                        copied = true
                    } label: { Label(copied ? "已复制接入信息" : "复制接入信息", systemImage: copied ? "checkmark" : "doc.on.doc") }
                    Button { confirmation = .rotate } label: { Label("轮换 Client Secret", systemImage: "key.horizontal") }
                        .disabled(client.busy)
                } header: { Text("接入凭据") } footer: {
                    Text("Client Secret 仅在创建或轮换时显示，无法再次查看。")
                }
                if client.busy { Section { ProgressView("正在更新应用…") } }
                if let errorMessage { Section { Text(errorMessage).font(.footnote).foregroundStyle(.red) } }
                Section {
                    HakoDeleteButton(title: "删除应用") {
                        deletionContext = client.context
                        confirmingDeletion = true
                    }
                    .listRowBackground(Color.clear)
                    .disabled(client.busy)
                }
            } else {
                ContentUnavailableView("应用暂不可用", systemImage: "square.stack.3d.up", description: Text("请返回并刷新列表，或验证当前 Hako 登录。"))
            }
        }
        .navigationTitle(application?.name ?? "第三方应用").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if let application {
                    Button { edit(application) } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("编辑应用配置")
                        .accessibilityHint("配置登录方式、金融数据权限及 OIDC 接入")
                        .disabled(client.busy)
                }
            }
        }
        .alert(confirmation == .rotate ? "轮换 Client Secret？" : "停用应用？", isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } })) {
            let action = confirmation
            Button(action == .rotate ? "轮换 Secret" : "停用应用", role: .destructive) {
                guard let application else { return }
                Task {
                    errorMessage = nil
                    do {
                        if action == .rotate { showCredential(try await client.rotate(application)) }
                        else { try await client.setEnabled(application, enabled: false) }
                    } catch is CancellationError { }
                    catch { errorMessage = error.localizedDescription }
                }
            }
            Button("取消", role: .cancel) { }
        } message: {
            Text(confirmation == .rotate ? "旧 Secret 会立即失效，已有的待授权请求、授权码和 Hako 访问授权也会失效。请同步更新应用后端配置。" : "该应用无法再发起新的 Hako 登录，已有的待授权请求、授权码和 Hako 访问授权将失效。第三方应用自己的登录会话由它管理。")
        }
        .hakoDeleteConfirmation(
            application.map { Text("删除「\($0.name)」？") } ?? Text("删除应用？"),
            isPresented: $confirmingDeletion,
            message: Text("应用登记将被永久删除，待处理的登录请求、授权码和已有 Hako 授权会失效。"),
            disabled: client.busy || application == nil || deletionContext != client.context,
            onDismiss: { deletionContext = nil }
        ) {
            guard let application, let expected = deletionContext else { return }
            Task { await delete(application, context: expected) }
        }
        .onChange(of: client.context) { _, _ in
            errorMessage = nil
            confirmation = nil
            confirmingDeletion = false
            deletionContext = nil
            copied = false
        }
    }
    @MainActor private func delete(_ application: ConsoleApplication, context: String) async {
        guard client.context == context else { return }
        errorMessage = nil
        do {
            try await client.remove(application)
            dismiss()
        } catch is CancellationError { }
        catch { errorMessage = error.localizedDescription }
    }
    @MainActor private func setEnabled(_ application: ConsoleApplication, _ enabled: Bool) async {
        errorMessage = nil
        do { try await client.setEnabled(application, enabled: enabled) }
        catch is CancellationError { }
        catch { errorMessage = error.localizedDescription }
    }
}
