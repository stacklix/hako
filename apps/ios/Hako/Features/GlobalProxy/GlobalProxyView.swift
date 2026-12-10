import SwiftUI
import Combine

struct GlobalProxyView: View {
    @StateObject private var store = GlobalProxyStore.shared
    @State private var settings = false
    @State private var bypass = false
    @State private var tests = false
    @State private var modeMenu = false
    @Environment(\.scenePhase) private var scenePhase
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                hero.zIndex(2)
                VStack(alignment: .leading, spacing: 8) {
                    HStack { Text(store.connected ? "当前连接" : "连接入口"); Spacer(); Text(store.selectedClient == nil ? "未选择" : endpoint.protocolKind.title) }.font(.subheadline).foregroundStyle(.secondary).padding(.horizontal, 4)
                    VStack(spacing: 0) {
                        Button { settings = true } label: { connectionEntry }.buttonStyle(.plain)
                        Divider().padding(.horizontal, 18)
                        HStack {
                            Text("网络环境"); Spacer()
                            Text(networkTitle).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                        }.padding(18)
                        Divider().padding(.horizontal, 18)
                        HStack {
                            Text("地址类型"); Spacer()
                            Text(store.selectedClient?.addressType.title ?? "未选择").foregroundStyle(.secondary)
                        }.padding(18)
                        Divider().padding(.horizontal, 18)
                        HStack {
                            Text("身份认证"); Spacer()
                            Text(store.selectedClient == nil ? "未选择" : endpoint.authenticationEnabled ? "已启用" : "未启用").foregroundStyle(.secondary)
                        }.padding(18)
                    }.background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 17))
                    if endpoint.hasInsecurePassword(in: store.selectedScope) {
                        Label("公网 SOCKS5 密码传输不安全，建议更换加密协议。", systemImage: "exclamationmark.triangle")
                            .font(.footnote).foregroundStyle(HakoStyle.adaptive(0x8b4e00, 0xffd293)).padding(.horizontal, 4)
                    } else if endpoint.protocolKind == .trojan {
                        Text("TLS 加密 · 服务器证书校验已开启").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                    } else if endpoint.protocolKind == .shadowsocks {
                        Text(endpoint.shadowsocks.cipher.rawValue + " · 加密传输").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                    }
                    Text(store.connectionDetail).font(.footnote).foregroundStyle(.secondary)
                }
                Button { settings = true } label: {
                    HStack {
                        Text("管理客户端"); Spacer()
                        Text("\(store.configuration.clients.count) 个").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                    }.font(.subheadline).padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13))
                }.buttonStyle(.plain)
                Button { bypass = true } label: {
                    HStack {
                        Text("排除规则"); Spacer()
                        Text("内置规则 · 自定义 \(store.bypass.rules.count) 条").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                    }.font(.subheadline).padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13))
                }.buttonStyle(.plain)
                Button { tests = true } label: {
                    HStack {
                        Text("代理测试"); Spacer()
                        Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
                    }.font(.subheadline).padding(18).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 13))
                }.buttonStyle(.plain)
                Text("网络切换后自动重新连接，锁屏或切换应用后保持连接。\n首次连接需允许 Hako 添加 VPN 配置。")
                    .font(.footnote).foregroundStyle(.secondary).lineSpacing(5).padding(.horizontal, 4)
                if let warning = store.activityWarning {
                    Label(warning, systemImage: "info.circle").font(.footnote).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
            }.padding(20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle("全局代理").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                NavigationLink { GlobalProxyTrafficView(store: store) } label: { Image(systemName: "chart.bar.xaxis") }
                    .accessibilityLabel("详细流量统计")
                Button { settings = true } label: { Image(systemName: "slider.horizontal.3") }.accessibilityLabel("全局代理设置")
            }
        }
        .sheet(isPresented: $settings) { GlobalProxySettingsView(store: store) }
        .sheet(isPresented: $bypass) { GlobalProxyBypassView(store: store) }
        .sheet(isPresented: $tests) { GlobalProxyTestView(store: store) }
        .task { await store.load(); store.synchronizeTrustedWiFi() }
        .onReceive(timer) { _ in if scenePhase == .active { store.refresh() } }
        .onChange(of: scenePhase) { _, value in if value == .active { store.refresh(); store.synchronizeTrustedWiFi() } }
        .alert("全局代理", isPresented: Binding(get: { store.error != nil }, set: { if !$0 { store.error = nil } })) {
            Button("好", role: .cancel) { store.error = nil }
        } message: { Text(store.error ?? "") }
    }

    private var connectionEntry: some View {
        HStack(spacing: 14) {
            Image(systemName: "arrow.left.arrow.right").font(.title2).frame(width: 44, height: 44)
                .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 5) {
                Text(store.selectedClient?.name ?? "请选择代理客户端").font(.headline)
                Text(store.selectedClient?.endpoint.address ?? "前往客户端列表添加或选择")
                    .font(.subheadline).foregroundStyle(.secondary).textSelection(.enabled)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 5)
            Image(systemName: "chevron.right")
                .font(.footnote).foregroundStyle(.tertiary)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(18).contentShape(Rectangle())
    }

    private var networkTitle: String {
        LocalNetworkService.shared.isLocal ? "内网" : "公网"
    }
    private var endpoint: ProxyEndpoint { store.selectedClient?.endpoint ?? ProxyEndpoint() }
    private var hero: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .center) {
                HStack(spacing: 9) {
                    Circle().fill(store.connected ? Color.green : Color.secondary).frame(width: 9, height: 9)
                    Text(store.title).font(.title2.bold())
                }
                Spacer(minLength: 8)
                Button { withAnimation(.easeInOut(duration: 0.15)) { modeMenu.toggle() } } label: {
                    HStack(spacing: 5) { Text(store.configuration.mode.title); Image(systemName: "chevron.down").font(.caption) }
                        .font(.subheadline).foregroundStyle(.secondary).frame(minWidth: 54, minHeight: 44)
                }.buttonStyle(.plain).accessibilityLabel("连接方式：" + store.configuration.mode.title)
                    .overlay(alignment: .topTrailing) {
                        if modeMenu {
                            VStack(spacing: 0) {
                                ForEach(ProxyConnectionMode.allCases) { mode in
                                    Button { store.setMode(mode); modeMenu = false } label: {
                                        HStack { Text(mode.title); Spacer(); if store.configuration.mode == mode { Image(systemName: "checkmark") } }
                                            .font(.subheadline).padding(.horizontal, 16).frame(height: 44).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                    if mode != .specified { Divider() }
                                }
                            }.frame(width: 150).foregroundStyle(.primary)
                                .background(HakoStyle.adaptive(0xffffff, 0x2c2c2e), in: RoundedRectangle(cornerRadius: 12))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color(uiColor: .separator).opacity(0.3)))
                                .shadow(color: .black.opacity(0.12), radius: 14, y: 5).offset(y: 47)
                        }
                    }.zIndex(3)
            }.zIndex(1)
            if store.connected {
                Text("连接时长 " + ProxyTrafficLedger.duration(store.traffic.session.seconds)).font(.subheadline).monospacedDigit()
            } else {
                Text(store.preparing ? "正在准备代理连接…" : "连接后，通过可用的代理转发网络流量。")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
            Button { modeMenu = false; Task { await store.toggle() } } label: {
                Text(store.starting && !store.active ? "正在连接…" : store.active ? "断开连接" : "连接代理")
            }
                .buttonStyle(HakoActionButtonStyle(primary: !store.active))
                .disabled(store.busy || (store.starting && !store.active) || store.status == .disconnecting || (!store.active && !store.canConnect))
            Divider()
            HStack(alignment: .top, spacing: 16) {
                trafficColumn("↑ 上传", rate: store.connected ? store.traffic.samples.last?.upload ?? 0 : 0, count: store.traffic.session.bytes.upload)
                trafficColumn("↓ 下载", rate: store.connected ? store.traffic.samples.last?.download ?? 0 : 0, count: store.traffic.session.bytes.download)
            }
        }.padding(22).background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18))
    }
    private func trafficColumn(_ title: String, rate: Double, count: Int64) -> some View {
        let formatted = ProxyTrafficLedger.rate(rate)
        return VStack(alignment: .leading, spacing: 7) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(formatted.0).font(.title2.weight(.medium)).monospacedDigit()
                Text(formatted.1).font(.caption).foregroundStyle(.secondary)
            }.minimumScaleFactor(0.8).lineLimit(1)
            Text("本次 " + ProxyTrafficLedger.bytes(count)).font(.footnote).foregroundStyle(.secondary).monospacedDigit()
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension View {
    @ViewBuilder func hiddenConditionally(_ hidden: Bool) -> some View { if !hidden { self } }
}
