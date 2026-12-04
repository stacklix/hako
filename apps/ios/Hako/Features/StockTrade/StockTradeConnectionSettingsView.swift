import SwiftUI

struct StockTradeConnectionSettingsView: View {
    @ObservedObject var store: StockTradeStore
    @Binding var draft: StockTradeConnection
    @Binding var message: String?
    let hasChanges: Bool
    let save: () -> Bool
    let discard: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var confirmingDiscard = false
    @State private var local = false
    @State private var metadata: StockTradeMeta?
    @State private var metadataRoute: StockTradeRoute?
    @State private var metadataError: String?
    @State private var reading = false
    @State private var readingID = UUID()
    @State private var reload = UUID()
    @State private var testing = false
    @State private var publicRevision = UUID()
    @State private var testResults: [Bool: String] = [:]
    @State private var testErrors: [Bool: String] = [:]
    @State private var feedback: [Bool: HakoConnectionTestFeedback] = [:]

    private struct MetadataRequest: Hashable {
        let connection: StockTradeConnection
        let local: Bool
        let reload: UUID
        let publicRevision: UUID
    }
    private var request: MetadataRequest { .init(connection: draft, local: store.networkIsLocal, reload: reload, publicRevision: publicRevision) }
    private var selected: StockTradeRoute? { try? draft.route(isLocal: store.networkIsLocal) }
    private var busy: Bool { store.authenticating || store.loading || testing }

    var body: some View {
        StockTradeScreen {
            VStack(alignment: .leading, spacing: 6) {
                Text("当前访问 · " + (selected?.title ?? (store.networkIsLocal ? "内网直连" : "公网连接")))
                    .font(.caption).foregroundStyle(.secondary)
                if let selected { Text(selected.address).font(.subheadline).textSelection(.enabled) }
                else { Text(store.networkIsLocal ? "请配置内网地址；不会改用公网。" : "请开启公网连接，并在主应用选择公网地址。")
                    .font(.footnote).foregroundStyle(.orange) }
                Text(store.networkIsLocal ? "登录、续期和选股请求均通过内网访问。" : "离开可信内网后，通过公网访问。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            HakoUnderlineTabs(title: "网络地址配置", options: [false, true], selection: $local) { $0 ? "内网" : "公网" }
            addressFields.disabled(busy)
            Button(action: test) { HakoConnectionTestLabel(local: local, testing: testing, feedback: feedback[local]) }
                .buttonStyle(HakoActionButtonStyle(primary: false, outlined: true))
                .disabled(busy || (local ? (draft.localAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty : !draft.usesPublicConnection))
            if let result = testResults[local] { StockTradeFootnote(text: result) }
            if let error = testErrors[local] { StockTradeMessage(text: error) }
            StockTradeSectionLabel(title: "后台授权配置")
            StockTradeCard {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        if reading { ProgressView().controlSize(.small) }
                        Text(metadataStatus).font(.caption).foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("重新读取") { reload = UUID() }.font(.caption).disabled(reading || testing)
                    }
                    Divider()
                    HakoLabeledValue(label: "Hako Client ID", value: metadata?.auth.clientId ?? "—")
                    Divider()
                    HakoLabeledValue(label: "Hako 登记来源", value: metadata?.auth.applicationOrigin ?? "—")
                }
            }
            if let metadataError { StockTradeMessage(text: metadataError) }
            StockTradeFootnote(text: "由当前连接的后台自动提供，无需手动填写。内网环境下通过内网读取；登记来源仅用于核对授权身份。")
            if let message { StockTradeMessage(text: message) }
        }
        .navigationTitle("连接设置").navigationBarTitleDisplayMode(.inline)
        .navigationBarBackButtonHidden(true)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button { if hasChanges { confirmingDiscard = true } else { dismiss() } }
                label: { Image(systemName: "chevron.left") }.accessibilityLabel("返回 Cerno 设置")
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button { if save() { dismiss() } } label: { Image(systemName: "checkmark") }
                    .accessibilityLabel("保存 Cerno 连接设置").disabled(!hasChanges || busy)
            }
        }
        .onAppear { local = store.networkIsLocal }
        .onChange(of: draft) { _, _ in message = nil; testResults = [:]; testErrors = [:]; feedback = [:]; metadata = nil; metadataRoute = nil }
        .onReceive(NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave)) { _ in
            publicRevision = UUID(); testResults = [:]; testErrors = [:]; feedback = [:]
        }
        .onReceive(NotificationCenter.default.publisher(for: HakoRouteTokenVault.didSave)) { _ in
            publicRevision = UUID(); testResults = [:]; testErrors = [:]; feedback = [:]
        }
        .task(id: request) { await readMetadata() }
        .alert("有尚未保存的修改", isPresented: $confirmingDiscard) {
            Button("继续编辑", role: .cancel) { }
            Button("放弃并返回", role: .destructive) { discard(); dismiss() }
        } message: { Text("返回后，本次连接修改将不会保存。") }
    }

    @ViewBuilder private var addressFields: some View {
        if local {
            StockTradeCard(padding: 0) {
                HakoFormTextInput(title: "后端基础地址（可选）", placeholder: "填写后端基础地址",
                    text: Binding(get: { draft.localAddress ?? "" }, set: { draft.localAddress = $0 }), keyboard: .URL)
                if (draft.localAddress ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("http:") {
                    Divider().padding(.horizontal, 16)
                    Toggle("允许不加密的 HTTP 连接", isOn: Binding(get: { draft.allowHTTP == true }, set: { draft.allowHTTP = $0 }))
                        .font(.subheadline).padding(16)
                }
            }
            StockTradeFootnote(text: "识别为可信内网后，只通过此地址访问。地址未配置或连接失败时提示错误，不回退公网。基础地址无需追加 api/v1。")
        } else {
            StockTradeCard(padding: 0) {
                Toggle("使用公网连接", isOn: Binding(get: { draft.usesPublicConnection }, set: { draft.publicEnabled = $0 }))
                    .font(.subheadline).padding(16)
                Divider().padding(.horizontal, 16)
                if draft.usesPublicConnection {
                    VStack(alignment: .leading, spacing: 14) {
                        HakoPublicConnectionFields()
                        Divider()
                        HakoRouteAppIDField(identity: draft.routeIdentity)
                        Divider()
                        HakoRouteAuthenticationFields(enabled: $draft.routeAuthenticationEnabled,
                            appID: draft.routeIdentity.appID, showsAppID: false)
                    }.padding(16)
                } else { Text("已停用公网连接。").font(.footnote).foregroundStyle(.secondary).padding(16) }
            }
            StockTradeFootnote(text: "仅在不属于可信内网时使用公网连接。切换标签只编辑配置，不改变当前访问线路。")
        }
    }
    private var metadataStatus: String {
        if reading { return store.networkIsLocal ? "正在从内网后台读取…" : "正在从公网后台读取…" }
        if let metadataRoute { return metadataRoute.local ? "已从内网后台读取" : "已从公网后台读取" }
        return metadataError == nil ? "等待从后台读取" : "后台读取失败"
    }
    private func readMetadata() async {
        let ticket = UUID(), value = draft
        readingID = ticket; reading = true; metadata = nil; metadataRoute = nil; metadataError = nil
        defer { if readingID == ticket { reading = false } }
        do {
            try await Task.sleep(for: .milliseconds(300))
            let result = try await store.inspectConnection(value)
            try Task.checkCancellation()
            guard readingID == ticket, value == draft else { return }
            metadataRoute = result.0; metadata = result.1
        } catch {
            guard !HTTPTransport.isTaskCancellation(error), readingID == ticket, value == draft else { return }
            metadataError = (store.networkIsLocal ? "无法通过内网读取授权配置；不会改用公网。" : "无法读取后台授权配置。") + error.localizedDescription
        }
    }
    private func test() {
        let value = draft, routeLocal = local, revision = publicRevision
        testing = true; testResults[routeLocal] = nil; testErrors[routeLocal] = nil; feedback[routeLocal] = nil
        Task { @MainActor in
            defer { testing = false }
            do {
                let (route, _) = try await store.inspectConnection(value, local: routeLocal)
                try Task.checkCancellation()
                guard value == draft, revision == publicRevision else { return }
                testResults[routeLocal] = route.title + " · 连接可用，后台授权配置已读取。"
                feedback[routeLocal] = .init(succeeded: true)
            } catch {
                guard !HTTPTransport.isTaskCancellation(error), value == draft, revision == publicRevision else { return }
                testErrors[routeLocal] = error.localizedDescription; feedback[routeLocal] = .init(succeeded: false)
            }
        }
    }
}
