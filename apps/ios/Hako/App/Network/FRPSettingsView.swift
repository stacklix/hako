import SwiftUI

struct FRPSettingsView: View {
    @ObservedObject private var service = FRPService.shared
    @State private var showingValidation = false
    @State private var draft = FRPConfiguration()
    @State private var original = FRPConfiguration()
    @State private var target = ""
    @State private var storageError: String?
    @State private var loaded = false

    var body: some View {
        Form {
            configurationSections
            HStack(spacing: 12) {
                Button("保存配置") { _ = save() }
                    .buttonStyle(HakoActionButtonStyle())
                    .disabled(draft == original || !configurationValid)
                Button("验证") { validate() }
                    .buttonStyle(HakoActionButtonStyle())
                    .disabled(!configurationValid)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            Text("验证前会保存当前配置，并在检查页显示连接过程与结果。")
                .font(.footnote).foregroundStyle(.secondary)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
        }
        .disabled(!loaded)
        .navigationTitle("FRP 配置").navigationBarTitleDisplayMode(.inline)
        .scrollContentBackground(.hidden).background(HakoStyle.background)
        .task {
            guard !loaded else { return }
            do { draft = try service.load(); original = draft; loaded = true }
            catch { storageError = "无法读取 FRP 安全配置，请解锁设备后重新打开。" }
        }
        .sheet(isPresented: $showingValidation) {
            SettingsSheet(title: "FRP 连接检查") {
                diagnosticsForm
            }
        }
        .alert("FRP 配置", isPresented: Binding(get: { storageError != nil }, set: { if !$0 { storageError = nil } })) {
            Button("好") { storageError = nil }
        } message: { Text(storageError ?? "") }
    }

    @ViewBuilder private var configurationSections: some View {
        Section("frps 连接") {
            Toggle("TCP 多路复用（与 frps 一致）", isOn: $draft.tcpMux)
            Toggle("启用 TLS", isOn: $draft.useTLS)
                .accessibilityLabel("启用 frps TLS")
            Toggle("校验 frps 证书", isOn: $draft.verifyTLSCertificate)
                .disabled(!draft.useTLS).accessibilityLabel("校验 frps TLS 证书")
            if draft.useTLS && !draft.verifyTLSCertificate {
                Text("仅使用 TLS 加密，不校验证书链、有效期或主机名。无法确认 frps 身份；此设置只影响 frps 连接。")
                    .font(.footnote).foregroundStyle(.secondary)
            }
            field("主机（不含协议和端口）") { text("frps.example.com", $draft.serverHost, label: "frps 主机") }
            field("端口") { TextField("7000", value: $draft.serverPort, format: .number).keyboardType(.numberPad).accessibilityLabel("frps 端口") }
            field("TLS 主机名（留空沿用主机）") { text("frps.example.com", $draft.tlsServerName, label: "TLS 主机名") }
                .disabled(!draft.useTLS)
            field("私有 CA PEM（可选）") {
                TextEditor(text: $draft.trustedCAPEM).font(.system(.caption, design: .monospaced))
                    .frame(minHeight: 90).accessibilityLabel("私有 CA PEM")
            }.disabled(!draft.useTLS || !draft.verifyTLSCertificate)
            field("Token") { SecureField("服务器 Token", text: $draft.token).accessibilityLabel("frps Token") }
            field("Visitor user（可选）") { text("", $draft.user, label: "Visitor user") }
        }
        Section("STCP / SOCKS5 被访问端") {
            field("完整 STCP 名称（含被访问端 user 前缀）") { text("hako.socks", $draft.proxyName, label: "完整 STCP 名称") }
            field("secretKey") { SecureField("STCP secretKey", text: $draft.secretKey).accessibilityLabel("STCP secretKey") }
            field("SOCKS5 用户名（可选）") { text("", $draft.socksUsername, label: "SOCKS5 用户名") }
            field("SOCKS5 密码（可选）") { SecureField("", text: $draft.socksPassword).accessibilityLabel("SOCKS5 密码") }
        }
        Section { Text("保存后断开当前连接。敏感配置仅保存在本机 Keychain，不写入日志或云备份。") }
            .font(.footnote).foregroundStyle(.secondary)
    }

    private var diagnosticsForm: some View {
        Form {
            Section {
                statusRow("传输配置", original.useTLS ? "TCP + TLS" : "TCP（未启用 TLS）")
                if original.useTLS { statusRow("frps 证书校验", original.verifyTLSCertificate ? "开启" : "关闭（仅加密）") }
                statusRow("当前连接", service.localPort != nil && service.status.loggedIn ? "已连接" : service.busy ? "连接 / 测试中" : "未连接")
                ForEach(FRPStage.allCases, id: \.self) { stage in
                    diagnosticRow(stage)
                }
                if let reason = service.diagnostic.ended {
                    Text("\(reason)。以上结果属于本次尝试，已通过不代表连接仍在线。")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button(service.busy ? "取消验证" : "重新验证") {
                    if service.busy { service.disconnect() } else { service.connect() }
                }.buttonStyle(HakoActionButtonStyle())
                if service.localPort != nil && !service.busy {
                    Button("断开连接") { service.disconnect() }
                        .buttonStyle(HakoActionButtonStyle(primary: false))
                }
                if let error = service.error ?? service.status.failure { Text(error).foregroundStyle(.red) }
            } header: { Text("Swift STCP visitor · 实验") } footer: {
                Text("仅前台按需连接。公网打开或刷新路由器时，会按已保存的配置建立连接；进入后台会断开。下方测试请求也使用此连接。监听和 STCP 握手成功不代表被访问端或内网目标可达。")
            }
            Section("内网目标测试") {
                field("原始 HTTP / HTTPS URL") {
                    TextField("http://192.168.0.1/", text: $target)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
                        .accessibilityLabel("内网测试 URL")
                }
                Button("通过 FRP 请求") { service.test(target) }
                    .buttonStyle(HakoActionButtonStyle()).disabled(service.busy || service.localPort == nil || target.isEmpty)
                if let result = service.targetResult { Text(result).font(.subheadline) }
            }
            Section {
                Text("适配和验收基线为 FRP \(FRPWire.version)，使用默认 v1 协议；其他版本暂不承诺兼容。支持 TCP、可选 TLS、Token 鉴权及 STCP。TCP 多路复用默认开启，须与 frps 配置一致。不支持 v2 协议、OIDC、XTCP、QUIC/KCP、压缩、STCP 额外加密、VPN 或后台保活。")
                Text("TLS 证书校验默认开启，可明确关闭以使用 frps 自动生成的证书。关闭校验时仍加密，但不验证 frps 身份；内网 HTTPS 目标的证书校验不受影响。bindPort 不能与 vhostHTTPSPort 共用。关闭 TLS 后使用无 TLS 保护的 TCP，frps 须允许非 TLS 连接。")
            }.font(.footnote).foregroundStyle(.secondary)
        }
        .scrollContentBackground(.hidden).background(HakoStyle.background)
    }

    private var configurationValid: Bool { loaded && (try? draft.validate()) != nil }

    private func save() -> Bool {
        do {
            try service.save(draft)
            original = draft
            return true
        } catch {
            storageError = "FRP 配置保存失败，原配置已保留。"
            return false
        }
    }

    private func validate() {
        guard configurationValid else { return }
        if draft != original && !save() { return }
        service.connect()
        showingValidation = true
    }
    private func statusRow(_ name: String, _ value: String) -> some View {
        LabeledContent(name, value: value)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
    private func diagnosticRow(_ stage: FRPStage) -> some View {
        let step = service.diagnostic[stage]
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(stage.title)
                Spacer(minLength: 12)
                Text(step.state.rawValue).foregroundStyle(step.state == .failed ? Color.red : Color.secondary)
            }
            if !step.detail.isEmpty { Text(step.detail).font(.footnote).foregroundStyle(.secondary) }
            if let elapsed = step.elapsed {
                Text("耗时 \(elapsed, specifier: "%.2f") 秒").font(.caption).foregroundStyle(.secondary)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
            .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
    private func field<Content: View>(_ name: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(name).font(.subheadline).foregroundStyle(.secondary)
            content()
        }.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
    private func text(_ prompt: String, _ value: Binding<String>, label: String) -> some View {
        TextField(prompt, text: value).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel(label)
    }
}
