import SwiftUI
import PhotosUI
import ImageIO

private enum BuildCenterIconImage {
    static func prepare(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 256,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { throw HakoError(message: "无法读取此图片，请选择其他图片。") }
        let image = UIImage(cgImage: thumbnail)
        for pixels in [128, 96, 64] {
            let size = CGSize(width: CGFloat(pixels), height: CGFloat(pixels))
            let format = UIGraphicsImageRendererFormat(); format.scale = 1; format.opaque = true
            let square = UIGraphicsImageRenderer(size: size, format: format).image { context in
                UIColor.white.setFill(); context.fill(CGRect(origin: .zero, size: size))
                let scale = CGFloat(pixels) / min(image.size.width, image.size.height)
                let width = image.size.width * scale, height = image.size.height * scale
                image.draw(in: CGRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height))
            }
            for quality in [0.85, 0.65, 0.45] {
                if let encoded = square.jpegData(compressionQuality: CGFloat(quality)), encoded.count <= BuildCenterApplication.maximumIconBytes { return encoded }
            }
        }
        throw HakoError(message: "图标压缩失败，请选择其他图片。")
    }
}

struct BuildCenterManagementView: View {
    @ObservedObject private var store = BuildCenterStore.shared
    @State private var editingConnection = false
    @State private var editingApplication: BuildCenterApplication?
    @State private var errorMessage: String?
    var body: some View {
        SettingsSheet(title: "应用与来源", closePlacement: .topBarTrailing, closeSystemImage: "checkmark") {
            Form {
                if let error = store.configurationError { Section { BuildCenterErrorText(message: error) } }
                Section {
                    Button { editingConnection = true } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "server.rack")
                            VStack(alignment: .leading, spacing: 4) {
                                Text(store.configuration.connection.displayName)
                                Text(store.configuration.connection.isConfigured ? "服务连接与构建触发设置" : "未配置，点此填写服务连接").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }.buildCenterFullRow().contentShape(Rectangle())
                    }.buttonStyle(.plain)
                } header: { Text("构建服务") } footer: { Text("所有应用共用此服务连接和构建触发地址。") }
                Section("内置应用") {
                    HStack(spacing: 12) {
                        BuildCenterApplicationIcon(application: .hako)
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Hako")
                            Text("自动显示当前版本与构建记录").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        Text("无需配置").font(.caption2).foregroundStyle(.secondary)
                    }.buildCenterFullRow()
                }
                Section {
                    ForEach(store.configuration.applications) { app in
                        Button { editingApplication = app } label: {
                            HStack(spacing: 12) {
                                BuildCenterApplicationIcon(application: app)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(app.name)
                                    Text(app.bundleID).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                            }.buildCenterFullRow().contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).hakoReorderRow()
                        .accessibilityHint("编辑应用")
                    }
                    .onMove { from, to in perform { try store.reorder(from: from, to: to) } }
                    Button { editingApplication = BuildCenterApplication() } label: {
                        Label("添加应用", systemImage: "plus").frame(maxWidth: .infinity, minHeight: 44)
                    }.buildCenterFullRow()
                } header: { Text("其他应用") } footer: { Text("这里只管理展示的应用，不改变服务端的发布与通知。") }
                if let errorMessage { Section { Text(errorMessage).font(.footnote).foregroundStyle(.red) } }
            }
        }
        .sheet(isPresented: $editingConnection) { BuildCenterConnectionEditor() }
        .sheet(item: $editingApplication) { app in BuildCenterApplicationEditor(application: app) }
    }
    private func perform(_ action: () throws -> Void) { do { try action(); errorMessage = nil } catch { errorMessage = error.localizedDescription } }
}

struct BuildCenterConnectionEditor: View {
    @ObservedObject private var store = BuildCenterStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var draft: BuildServiceConnection
    private let original: BuildServiceConnection
    @State private var errorMessage: String?
    @State private var checking = false
    @State private var feedback: String?
    @State private var testTask: Task<Void, Never>?
    @State private var serviceToken = ""
    @State private var savedToken = ""
    @State private var credentialError: String?
    @State private var credentialEndpoint: URL?

    init() {
        let connection = BuildCenterStore.shared.configuration.connection
        original = connection; _draft = State(initialValue: connection)
        if let endpoint = connection.buildTriggerURL {
            _credentialEndpoint = State(initialValue: endpoint)
            do {
                let token = try BuildServiceCredentials.read(for: endpoint)
                _serviceToken = State(initialValue: token); _savedToken = State(initialValue: token)
            } catch { _credentialError = State(initialValue: error.localizedDescription) }
        }
    }
    var body: some View {
        SettingsSheet(title: "构建服务", hasChanges: draft != original || serviceToken != savedToken,
                      saveEnabled: (draft.isEmpty || draft.isConfigured) && credentialError == nil && BuildServiceToken.validationMessage(serviceToken) == nil, onSave: save) {
            Form {
                Section("服务连接") {
                    HakoFormTextInput(title: "显示名称", placeholder: "填写便于识别的服务名称", text: $draft.name)
                    HakoPublicConnectionFields()
                    HakoFormTextInput(title: "公网服务路径", placeholder: "填写服务实际部署路径", text: Binding(
                        get: { draft.publicPath ?? "" }, set: { draft.publicPath = $0.isEmpty ? nil : $0 }), keyboard: .URL)
                    HakoFormTextInput(title: "局域网服务地址（可选）", placeholder: "填写局域网内的 HTTP 或 HTTPS 地址", text: $draft.localURL, keyboard: .URL)
                }
                Section {
                    Text("公网地址跟随主应用「公网连接管理」的当前选择，用于远程查询、下载和系统安装。这里只配置服务路径。可信局域网内优先使用局域网地址。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Section {
                    HakoFormTextInput(title: "构建触发路径", placeholder: "填写实际的构建接口路径", text: Binding(
                        get: { draft.triggerPath ?? "" }, set: { draft.triggerPath = $0.isEmpty ? nil : $0 }), keyboard: .URL)
                    HakoFormTextInput(title: "构建服务 Token", placeholder: "填写构建服务提供的 Token", text: $serviceToken, secure: true)
                        .disabled(draft.buildTriggerURL == nil)
                    if let message = BuildServiceToken.validationMessage(serviceToken) {
                        Text(message).font(.footnote).foregroundStyle(.red).buildCenterFullRow()
                    }
                } header: { Text("发起构建") } footer: {
                    Text("触发路径拼接在当前所选公网入口之后，不自动补齐。所有应用共用，提交时携带应用的 Bundle ID 和变更摘要。Token 按完整触发地址安全保存；切换公网入口或路径后重新读取对应 Token。路径留空时仍可查询历史。")
                }
                VStack(alignment: .leading, spacing: 10) {
                    Button { testConnection() } label: {
                        HStack { if checking { ProgressView().tint(HakoStyle.text) }; Text(checking ? "正在测试…" : "测试连接") }
                    }
                    .buttonStyle(HakoActionButtonStyle(primary: false, backgroundColor: HakoStyle.adaptive(0xe6e7eb, 0x303034)))
                    .disabled(checking || draft.validationMessage != nil)
                    if let feedback { Text(feedback).font(.footnote).foregroundStyle(.secondary) }
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                if let error = errorMessage ?? (draft.isEmpty ? nil : draft.validationMessage) { Section { Text(error).font(.footnote).foregroundStyle(.red) } }
                if let credentialError {
                    Section {
                        Text(credentialError).font(.footnote).foregroundStyle(.red)
                        Button("重试读取构建服务 Token") { loadCredentials(draft.buildTriggerURL) }
                    }
                }
            }
            .background { HakoFormKeyboardDismissal().allowsHitTesting(false) }
        }
        .onChange(of: draft) { _, _ in testTask?.cancel(); checking = false; feedback = nil; errorMessage = nil }
        .onReceive(NotificationCenter.default.publisher(for: HakoPublicConnectionVault.didSave)) { _ in
            testTask?.cancel(); checking = false; feedback = nil
            if draft.buildTriggerURL != credentialEndpoint { loadCredentials(draft.buildTriggerURL) }
        }
        .onChange(of: draft.buildTriggerURL) { _, endpoint in
            if endpoint != credentialEndpoint { loadCredentials(endpoint) }
        }
        .onDisappear { testTask?.cancel() }
    }
    private func save() {
        do {
            let endpoint = draft.buildTriggerURL
            guard endpoint == credentialEndpoint else {
                loadCredentials(endpoint)
                throw HakoError(message: "公网入口或触发路径已切换，请核对当前地址的 Token 后保存。")
            }
            if let endpoint { try BuildServiceCredentials.save(serviceToken, for: endpoint) }
            try store.saveConnection(draft)
            Task { await BuildPushSubscription.shared.syncBuildService() }
            dismiss()
        } catch { errorMessage = error.localizedDescription }
    }
    private func loadCredentials(_ endpoint: URL?) {
        credentialEndpoint = endpoint
        do {
            serviceToken = try endpoint.map { try BuildServiceCredentials.read(for: $0) } ?? ""
            savedToken = serviceToken; credentialError = nil
        } catch { serviceToken = ""; savedToken = ""; credentialError = error.localizedDescription }
    }
    private func testConnection() {
        checking = true; feedback = nil
        let connection = draft
        testTask = Task {
            let result = await BuildCenterClient().fetch(.hako, source: .service, previous: BuildCenterSourceState(),
                                                        connection: connection, preferLocal: AppNetworkService.shared.isLocal)
            guard !Task.isCancelled, draft == connection else { return }
            checking = false
            feedback = [result.buildError ?? "构建查询接口可用。", result.releaseError ?? "发布版本可用。", "本次测试未提交构建。"].joined(separator: "\n")
        }
    }
}

struct BuildCenterApplicationEditor: View {
    let onRemoved: () -> Void
    private let original: BuildCenterApplication
    @State private var draft: BuildCenterApplication
    @ObservedObject private var store = BuildCenterStore.shared
    @Environment(\.dismiss) private var dismiss
    @State private var errorMessage: String?
    @State private var confirmingRemoval = false
    @State private var checking = false
    @State private var feedback: String?
    @State private var testTask: Task<Void, Never>?
    @State private var selectedIcon: PhotosPickerItem?
    @State private var loadingIcon = false
    private var existing: Bool { store.configuration.applications.contains { $0.id == draft.id } }

    init(application: BuildCenterApplication, onRemoved: @escaping () -> Void = {}) {
        original = application; _draft = State(initialValue: application); self.onRemoved = onRemoved
    }
    var body: some View {
        SettingsSheet(title: existing ? "编辑应用" : "添加应用", hasChanges: draft != original,
                      saveEnabled: draft.validationMessage == nil && !draft.isBuiltin && !loadingIcon, onSave: save) {
            Form {
                Section("应用信息") {
                    HStack(spacing: 12) {
                        PhotosPicker(selection: $selectedIcon, matching: .images, photoLibrary: .shared()) {
                            HStack(spacing: 12) {
                                BuildCenterApplicationIcon(application: draft)
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("App 图标").font(.subheadline).foregroundStyle(.secondary)
                                    Text(loadingIcon ? "正在读取图片…" : (draft.iconData == nil ? "从相册选择" : "更换图标"))
                                }
                                Spacer(minLength: 0)
                                if loadingIcon { ProgressView() }
                            }.contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).disabled(loadingIcon)
                        .accessibilityLabel("从相册选择 App 图标")
                        if draft.iconData != nil {
                            Button("移除", role: .destructive) { selectedIcon = nil; draft.iconData = nil }
                                .buttonStyle(.borderless).accessibilityLabel("移除 App 图标")
                        }
                    }.buildCenterFullRow()
                    HakoFormTextInput(title: "应用名称", placeholder: "填写应用名称", text: $draft.name)
                    HakoFormTextInput(title: "Bundle ID", placeholder: "me.example.app", text: $draft.bundleID)
                }
                Section {
                    Toggle("查看此来源", isOn: $draft.serviceEnabled).buildCenterFullRow()
                    if draft.serviceEnabled {
                        HakoFormTextInput(title: "应用标识", placeholder: "小写字母、数字和连字符", text: $draft.serviceAppID)
                    }
                } header: { Text(store.configuration.connection.displayName) } footer: {
                    if draft.serviceEnabled { Text("共用全局服务地址，读取该应用的发布版本与构建进度。") }
                }
                Section {
                    Toggle("查看此来源", isOn: $draft.githubEnabled).buildCenterFullRow()
                    if draft.githubEnabled {
                        HakoFormTextInput(title: "仓库", placeholder: "owner/repository", text: $draft.githubRepository)
                        HakoFormTextInput(title: "分支", placeholder: "master", text: $draft.githubBranch)
                        HakoFormTextInput(title: "工作流文件", placeholder: "ios.yml", text: $draft.githubWorkflow)
                        HakoFormTextInput(title: "发布页地址（可选）", placeholder: "https://example.github.io/app/", text: $draft.githubReleaseURL, keyboard: .URL)
                    }
                } header: { Text("GitHub Actions") } footer: { Text("GitHub 使用已有凭据，仅查询构建状态。") }
                if let message = errorMessage ?? (draft.name.isEmpty ? nil : draft.validationMessage) { Section { Text(message).font(.footnote).foregroundStyle(.red) } }
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        if existing {
                            HakoDeleteButton(title: "移除此应用") { confirmingRemoval = true }
                        }
                        Button { testConnection() } label: {
                            HStack { if checking { ProgressView().tint(HakoStyle.text) }; Text(checking ? "正在测试…" : "测试连接") }
                        }
                        .buttonStyle(HakoActionButtonStyle(primary: false, backgroundColor: HakoStyle.adaptive(0xe6e7eb, 0x303034)))
                        .disabled(checking || draft.validationMessage != nil)
                    }
                    if let feedback { Text(feedback).font(.footnote).foregroundStyle(.secondary) }
                    if existing {
                        Text("仅移除展示配置，已发布版本、构建记录和结果通知不受影响。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
            .disabled(draft.isBuiltin)
            .background { HakoFormKeyboardDismissal().allowsHitTesting(false) }
        }
        .onChange(of: draft) { _, _ in testTask?.cancel(); checking = false; feedback = nil; errorMessage = nil }
        .onDisappear { testTask?.cancel() }
        .alert("移除 \(draft.name)？", isPresented: $confirmingRemoval) {
            Button("取消", role: .cancel) {}
            Button("移除应用", role: .destructive) {
                do { try store.remove(draft.id); dismiss(); onRemoved() }
                catch { errorMessage = error.localizedDescription }
            }
        } message: { Text("已发布版本、构建记录和结果通知不受影响。") }
        .task(id: selectedIcon) {
            guard let item = selectedIcon else { loadingIcon = false; return }
            loadingIcon = true
            defer { if selectedIcon == item { loadingIcon = false; selectedIcon = nil } }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else { throw HakoError(message: "无法读取图片，请重新选择。") }
                try Task.checkCancellation()
                let icon = try BuildCenterIconImage.prepare(data)
                guard selectedIcon == item else { return }
                draft.iconData = icon; errorMessage = nil
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, selectedIcon == item else { return }
                errorMessage = error.localizedDescription
            }
        }
    }
    private func save() { do { try store.save(draft); dismiss() } catch { errorMessage = error.localizedDescription } }
    private func testConnection() {
        checking = true; feedback = nil
        let app = draft, connection = store.configuration.connection
        testTask = Task {
            var lines: [String] = []
            for source in app.sources {
                let token: String
                do { token = try TokenStore.read() }
                catch { token = "" }
                let result = await BuildCenterClient(token: token).fetch(app, source: source, previous: BuildCenterSourceState(),
                                                                        connection: connection, preferLocal: AppNetworkService.shared.isLocal)
                guard !Task.isCancelled, draft == app else { return }
                let title = source == .service ? connection.displayName : "GitHub Actions"
                lines.append(title + "：" + (result.buildError ?? "构建接口可用。"))
                if app.releaseURL(source, connection: connection) != nil { lines.append(result.releaseError ?? "发布版本可用。") }
            }
            checking = false; feedback = lines.joined(separator: "\n")
        }
    }
}
