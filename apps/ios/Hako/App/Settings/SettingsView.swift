import SwiftUI

struct SettingsView: View {
    private enum SheetRoute: String, Identifiable {
        case favorites, server, scanner, applications, github, languageModel, webSearch, cloud, dataBackup, webhooks, tokens, routeTokens, storage, userAgent
        var id: String { rawValue }
    }
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(HakoAppearance.storageKey) private var appearance = HakoAppearance.system
    @AppStorage(HakoHTTPUserAgent.storageKey, store: HakoHTTPUserAgent.defaults) private var userAgentRules = Data()
    @ObservedObject private var network = AppNetworkService.shared
    @State private var sheet: SheetRoute?
    @State private var isVisible = false
    @State private var inForeground = false
    private var currentVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "未知"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "未知"
        return "\(version) (\(build))"
    }
    var body: some View {
        Form {
            Section("外观") {
                Picker("主题", selection: $appearance) {
                    ForEach(HakoAppearance.allCases, id: \.self) { option in
                        Text(option.title).tag(option)
                    }
                }
                .pickerStyle(.menu)
            }
            Section("应用") {
                Button { sheet = .favorites } label: {
                    settingsEntry("常用应用", systemImage: "star")
                }.hakoFormRow()
                NavigationLink { HakoApplicationOrderView() } label: {
                    Label("子应用排序", systemImage: "arrow.up.arrow.down")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            }
            Section("Hako 服务") {
                Button { sheet = .server } label: {
                    settingsEntry("服务器与登录", systemImage: "server.rack")
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                Button { sheet = .scanner } label: {
                    settingsEntry("扫码登录", systemImage: "qrcode.viewfinder")
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                Button { sheet = .applications } label: {
                    settingsEntry("第三方应用", systemImage: "square.stack.3d.up")
                }
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                Button { sheet = .webhooks } label: {
                    settingsEntry("通知Webhooks", systemImage: "link")
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            }
            Section("服务配置") {
                Button { sheet = .routeTokens } label: {
                    settingsEntry("公网连接管理", systemImage: "point.3.connected.trianglepath.dotted")
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                Button { sheet = .tokens } label: {
                    settingsEntry("金融 API Token", systemImage: "key")
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                Button { sheet = .dataBackup } label: {
                    settingsEntry("数据备份", systemImage: "externaldrive.badge.icloud")
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                Button { sheet = .cloud } label: {
                    settingsEntry("iCloud 与换机恢复", systemImage: "icloud")
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                Button { sheet = .github } label: {
                    settingsEntry("GitHub 配置", systemImage: "externaldrive.connected.to.line.below")
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                Button { sheet = .languageModel } label: {
                    settingsEntry("大模型配置", systemImage: "sparkles")
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                Button { sheet = .webSearch } label: {
                    settingsEntry("网络搜索", systemImage: "globe")
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            }
            Section("网络配置") {
                Button { sheet = .userAgent } label: {
                    HStack(spacing: 12) {
                        LabeledContent("User-Agent", value: userAgentRules.isEmpty ? "默认" : "已配置")
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .contentShape(Rectangle())
                }.hakoFormRow()
                LabeledContent("网络检测", value: network.isLocal ? "当前在局域网" : "当前在外网或未识别 Wi-Fi")
                NavigationLink { TrustedWiFiSettingsView() } label: {
                    LabeledContent("可信 Wi-Fi 登记", value: network.currentSSID ?? "Wi-Fi 与网络环境")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                NavigationLink { FRPSettingsView() } label: {
                    Label("FRP 配置", systemImage: "network")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            }
            Section {
                NavigationLink { HakoShortcutsView() } label: {
                    Label("快捷指令", systemImage: "square.stack.3d.up")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                NavigationLink { HakoShortcutHistoryView() } label: {
                    Label("快捷指令执行历史", systemImage: "clock.arrow.circlepath")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            } header: { Text("快捷指令") }
            Section("工具") {
                Button { sheet = .storage } label: {
                    settingsEntry("存储与缓存", systemImage: "internaldrive")
                }
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                NavigationLink { HakoHangDiagnosticsView() } label: {
                    Label("卡顿诊断", systemImage: "waveform.path.ecg")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                NavigationLink { HakoLogsView() } label: {
                    Label("日志", systemImage: "doc.text.magnifyingglass")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            }
            ServerVersionSection(currentVersion: currentVersion, active: isVisible && inForeground && sheet == nil)
        }.navigationTitle("设置")
            .scrollContentBackground(.hidden)
            .background(HakoStyle.background)
            .onAppear { isVisible = true }
            .onDisappear { isVisible = false }
            .onChange(of: scenePhase, initial: true) { _, phase in
                // Preserve the task across brief inactive transitions in the foreground.
                if phase == .active { inForeground = true }
                if phase == .background { inForeground = false }
            }
            .sheet(item: $sheet) { route in
                switch route {
                case .favorites: HakoFavoritesSheet()
                case .server: ServerSettingsView()
                case .scanner: ConsoleWebLoginView()
                case .applications: ConsoleApplicationsView()
                case .github: GitHubSettingsSheet()
                case .languageModel: LanguageModelSettingsSheet()
                case .webSearch: WebSearchSettingsSheet()
                case .userAgent: UserAgentSettingsView()
                case .tokens: HakoTokensView()
                case .routeTokens: HakoRouteTokensView()
                case .storage: HakoStorageView()
                case .cloud: HakoCloudSettingsView()
                case .dataBackup: HakoDataBackupSettings()
                case .webhooks:
                    SettingsSheet(title: "通知Webhooks") { HakoApplications.webhookSettings() }
                }
            }
    }
    private func settingsEntry(_ title: String, systemImage: String) -> some View {
        HStack {
            Label(title, systemImage: systemImage)
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(Rectangle())
    }

}
