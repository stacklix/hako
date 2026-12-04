import SwiftUI

struct RouterResourceView: View {
    @ObservedObject var store: RouterStore
    let resource: RouterResource
    var deviceMAC: String? = nil
    @State private var editor: RouterConfigurationEditorSelection?
    @State private var confirming: RouterConfigurationChange?
    @State private var rebooting = false
    @State private var waking: String?
    @State private var wakeEditor = false
    @State private var error: String?
    @State private var forwardSearch = ""
    @FocusState private var forwardSearchFocused: Bool
    @State private var requestedIPv6Firewall: Bool?
    @State private var requestedIPv6LAN: RouterIPv6LAN.Mode?
    @State private var ipv6WANEditor: RouterIPv6WANSelection?
    @State private var requestedIPv6Switch: [Int: Bool] = [:]
    private var data: RouterJSON { store.value(resource) }
    private var ready: Bool {
        store.canEdit(resource) && requestedIPv6Firewall == nil && requestedIPv6LAN == nil && requestedIPv6Switch.isEmpty
    }
    var body: some View {
        SettingsSheet(title: resource.title, isBusy: store.busy || requestedIPv6Firewall != nil || requestedIPv6LAN != nil || !requestedIPv6Switch.isEmpty) {
            if resource == .forward { forward }
            else { resourceForm }
        }
        .onChange(of: store.busy) { _, busy in if busy { forwardSearchFocused = false } }
        .task { await store.refresh([resource]) }
        .sheet(item: $editor) { selection in RouterConfigurationEditor(store: store, resource: resource, selection: selection) }
        .sheet(isPresented: $wakeEditor) { RouterWakeView(store: store) }
        .sheet(item: $ipv6WANEditor) { RouterIPv6ConfigurationView(store: store, selection: $0) }
        .alert(confirming?.kind == .delete ? resource == .forward ? "删除端口映射？" : "删除此配置？" : "保存此配置？", isPresented: Binding(get: { confirming != nil }, set: { if !$0 { confirming = nil } }), presenting: confirming) { change in
            Button("取消", role: .cancel) { confirming = nil }
            Button(change.kind == .delete ? "删除" : "保存", role: change.kind == .delete ? .destructive : nil) {
                Task { do { try await store.apply(change); error = nil } catch { self.error = error.localizedDescription }; confirming = nil }
            }
        } message: { change in
            if resource == .forward, let original = change.original {
                let mapping = RouterForwardMapping(id: change.section, original: original)
                Text("\(mapping.protocolTitle) · \(mapping.externalPorts)\n→ \(mapping.targetAddress)\n\(mapping.wanTitle)\n删除后，外部网络将无法通过此规则访问目标服务。")
            } else { Text("操作会修改路由器配置，并重新读取确认结果。") }
        }
        .alert("重启路由器？", isPresented: $rebooting) {
            Button("取消", role: .cancel) { }
            Button("重启", role: .destructive) { Task { do { try await store.reboot() } catch { self.error = error.localizedDescription } } }
        } message: { Text("所有网络连接将暂时中断。等待网络恢复后，请刷新确认。") }
        .alert("发送唤醒请求？", isPresented: Binding(get: { waking != nil }, set: { if !$0 { waking = nil } })) {
            Button("取消", role: .cancel) { waking = nil }
            Button("发送") { if let mac = waking { Task { do { try await store.wake(mac: mac) } catch { self.error = error.localizedDescription }; waking = nil } } }
        } message: { Text("\(waking ?? "")\n目标设备及网卡须支持网络唤醒；发送后需回查在线状态。") }
    }
    private var resourceForm: some View {
        Form {
            if let error = error ?? store.errors[resource] { Section { Text(error).font(.footnote).foregroundStyle(.orange) } }
            if store.resources[resource] != nil {
                if !store.freshResources.contains(resource) { Section { Text("以下为上次读取的信息，请刷新后再修改。").font(.footnote).foregroundStyle(.secondary) } }
                content
            } else if store.busy { Section { ProgressView("正在读取\(resource.title)…") } }
            else { Section { Text("尚未读取此功能，请刷新。").foregroundStyle(.secondary) } }
            Section {
                if let message = store.message { Text(message).font(.footnote).foregroundStyle(.orange) }
                if let date = store.resourceDates[resource] { Text("更新于 \(date.formatted(date: .omitted, time: .standard))").font(.caption).foregroundStyle(.secondary) }
                Button("刷新并核对状态") { Task { await store.refresh([resource]) } }.disabled(store.busy)
            }
        }.refreshable { await store.refresh([resource]) }
    }

    @ViewBuilder private var content: some View {
        switch resource {
        case .wan, .internet: wan
        case .hardware: hardware
        case .capabilities: capabilities
        case .ports: ports
        case .mesh: mesh
        case .dhcp: dhcp
        case .wireless: wireless
        case .guest: guest
        case .upnp: upnp
        case .forward: EmptyView()
        case .wirelessSchedule, .maintenance: schedules
        case .behavior: behavior
        case .advanced: advanced
        case .access: access
        case .logs: logs
        case .wake: wake
        case .ddns: ddns
        case .dmz: dmz
        }
    }
    private var wan: some View {
        Group {
            if resource == .internet { ipv6Settings }
            Section("IPv4") {
                RouterFact(title: "连接状态", value: data["network"]["wan_status"]["link_status"].enabled ? "已连接" : "未连接")
                RouterFact(title: "连接方式", value: data["network"]["wan_status"]["proto"].text.uppercased())
                RouterFact(title: "IP 地址", value: data["network"]["wan_status"]["ipaddr"].text)
                RouterFact(title: "网关", value: data["network"]["wan_status"]["gateway"].text)
                RouterFact(title: "主 DNS", value: data["network"]["wan_status"]["pri_dns"].text)
                RouterFact(title: "备用 DNS", value: data["network"]["wan_status"]["snd_dns"].text)
                RouterFact(title: "连接时长", value: RouterDisplay.duration(data["network"]["wan_status"]["up_time"].text))
            }
            ForEach(RouterIPv6.interfaces(data)) { interface in
                Section {
                    if interface.isWAN {
                        RouterFact(title: "连接状态", value: interface.status["link_status"].enabled ? "已连接" : "未连接")
                    }
                    RouterFact(title: interface.isWAN ? "连接方式" : "地址分配", value: interface.protocolTitle)
                    ForEach(interface.addresses) { address in
                        ipv6Address(address, title: "自身地址 · " + address.kind.rawValue)
                    }
                    if interface.addresses.isEmpty {
                        Text("状态接口未返回已分配的自身 IPv6 地址。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    if !interface.localAddressProvided {
                        Text("状态接口未返回 \(interface.title) 链路本地地址。")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if !interface.prefix.isEmpty { RouterFact(title: "地址前缀", value: interface.prefix) }
                    if let gateway = RouterIPv6Address(interface.status["ip6gw"].text) {
                        ipv6Address(gateway, title: "上游网关 · " + gateway.kind.rawValue)
                    }
                    RouterFact(title: "主 DNS", value: interface.status["pri_dns"].text)
                    RouterFact(title: "备用 DNS", value: interface.status["snd_dns"].text)
                } header: { Text("IPv6 · " + interface.title) }
            }
            Section {
                Text("列出状态接口返回的路由器自身地址；网关、DNS 与前缀单独展示。地址类型按地址范围判断，不代表公网可达性；临时或稳定地址属性未由接口提供。")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if resource == .internet { ipv6LAN; ipv6Firewall }
        }
    }

    private var ipv6Settings: some View {
        Section("IPv6 设置") {
            ForEach(RouterIPv6.interfaces(data).filter(\.isWAN)) { interface in
                let index = interface.id == "wanv6_status" ? 1 : Int(interface.id.dropFirst("wanv6_status_".count)) ?? 0
                if let enabled = RouterIPv6WANDraft.enabled(data, index: index) {
                    Toggle("启用 \(interface.title) IPv6", isOn: Binding(get: { requestedIPv6Switch[index] ?? enabled }, set: { value in
                        guard ready, requestedIPv6Switch.isEmpty, value != enabled else { return }
                        requestedIPv6Switch[index] = value
                        Task {
                            defer { requestedIPv6Switch[index] = nil }
                            do { try await store.apply(RouterIPv6WANDraft.switchChange(data: data, index: index, enabled: value)); error = nil }
                            catch { self.error = error.localizedDescription }
                        }
                    }))
                    .disabled(!ready || store.snapshot?.routerMode != true || !requestedIPv6Switch.isEmpty)
                    Button {
                        ipv6WANEditor = .init(id: index, original: data)
                    } label: {
                        HStack {
                            Text("\(interface.title) 上网、前缀与 DNS")
                            Spacer(); Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                    .disabled(!ready || store.snapshot?.routerMode != true || !enabled)
                } else { RouterFact(title: "\(interface.title) IPv6", value: "状态未知，请刷新核对") }
            }
            if !requestedIPv6Switch.isEmpty { ProgressView("正在切换并核对状态…") }
        }
    }

    private var ipv6LAN: some View {
        let lan = RouterIPv6LAN(data: data)
        return Section {
            if let mode = lan.mode {
                Picker("地址分配方式", selection: Binding(get: { requestedIPv6LAN ?? mode }, set: { value in
                    guard ready, requestedIPv6LAN == nil, value != mode else { return }
                    requestedIPv6LAN = value
                    Task {
                        defer { requestedIPv6LAN = nil }
                        do { try await store.apply(lan.change(mode: value)); error = nil }
                        catch { self.error = error.localizedDescription }
                    }
                })) {
                    ForEach(RouterIPv6LAN.Mode.allCases) { Text($0.title).tag($0) }
                }
                .disabled(!ready || store.snapshot?.routerMode != true || lan.unavailableReason != nil || requestedIPv6LAN != nil)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            } else { RouterFact(title: "地址分配方式", value: "未读取") }
            if let reason = lan.unavailableReason { Text(reason).font(.footnote).foregroundStyle(.secondary) }
            if requestedIPv6LAN != nil { ProgressView("正在切换并核对状态…") }
        } header: { Text("LAN IPv6 地址分配") } footer: {
            Text("DHCPv6 分配地址和 DNS；SLAAC 由设备自动生成地址，DNS 可通过 DHCPv6 或 RDNSS 提供。选择后立即生效，设备可能需要重新连接网络。")
        }
    }

    private var ipv6Firewall: some View {
        let firewall = RouterIPv6Firewall(data: data)
        return Section("IPv6 防火墙") {
            if firewall.supported == true, let enabled = firewall.enabled {
                Toggle("启用 IPv6 防火墙", isOn: Binding(get: { requestedIPv6Firewall ?? enabled }, set: { value in
                    guard ready, requestedIPv6Firewall == nil, value != enabled else { return }
                    requestedIPv6Firewall = value
                    Task {
                        defer { requestedIPv6Firewall = nil }
                        do { try await store.apply(firewall.change(enabled: value)); error = nil }
                        catch { self.error = error.localizedDescription }
                    }
                }))
                .disabled(!ready || requestedIPv6Firewall != nil)
                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                if requestedIPv6Firewall != nil { ProgressView("正在修改并核对状态…") }
                Text("关闭后，公网可能直接访问局域网设备的 IPv6 服务，请核对设备自身的访问保护。")
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                RouterFact(title: "状态", value: firewall.supported == false ? "当前模式不支持切换" : "未取得可修改状态")
            }
        }
    }

    private func ipv6Address(_ address: RouterIPv6Address, title: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(address.value).font(.subheadline.monospaced()).textSelection(.enabled)
                .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
    }
    private var hardware: some View {
        Section("路由器") {
            RouterFact(title: "型号", value: data["device_info"]["info"]["device_model"].text)
            RouterFact(title: "硬件版本", value: data["device_info"]["info"]["hw_version"].text)
            RouterFact(title: "固件版本", value: data["device_info"]["info"]["sw_version"].text)
            RouterFact(title: "工作模式", value: store.snapshot?.mode == 0 ? "路由模式" : store.snapshot?.mode == 1 ? "AP（有线中继）" : "无线中继")
            Text("切换工作模式、固件升级与备份恢复请使用路由器原厂管理页。").font(.footnote).foregroundStyle(.secondary)
            Button("重启路由器", role: .destructive) { rebooting = true }.disabled(!store.writable)
        }
    }
    private var capabilities: some View {
        let spec = data["function"]["new_module_spec"]
        return Section("当前固件能力") {
            RouterFact(title: "无线频段", value: "2.4 GHz / 5 GHz")
            RouterFact(title: "IPv6", value: spec["ipv6"].enabled ? "支持" : "未声明")
            RouterFact(title: "易展 Mesh", value: spec["wifison_mesh"].enabled ? "支持" : "未声明")
            RouterFact(title: "离线设备管理", value: spec["support_offline_sta_management"].enabled ? "支持" : "未声明")
            RouterFact(title: "Mesh 节点绑定", value: spec["support_wlan_sta_bind"].enabled ? "支持" : "未声明")
            RouterFact(title: "设备绑定 WAN", value: spec["support_sta_bind_wan"].enabled ? "支持" : "未声明")
            RouterFact(title: "物理端口", value: spec["switch_port_num"].text)
            RouterFact(title: "双 WAN", value: spec["port_custom_sub_func"].array.contains { $0.text == "mwan" } ? "支持" : "未声明")
            RouterFact(title: "IPTV", value: spec["port_custom_sub_func"].array.contains { $0.text == "iptv" } ? "支持" : "未声明")
            RouterFact(title: "端口聚合", value: spec["port_custom_sub_func"].array.contains { $0.text == "lag" } ? "支持" : "未声明")
        }
    }
    private var ports: some View {
        Section("连接与协商速率") {
            ForEach(RouterPort.all(data)) { port in RouterFact(title: "\(port.name) · \(port.role)", value: port.rate) }
        }
    }
    private var mesh: some View {
        Group {
            Section("主路由") { RouterFact(title: "状态", value: store.fresh ? "已连接" : "待刷新") }
            Section("子路由") {
                ForEach(data["hyfi"]["connected_ext"].rows, id: \.0) { key, node in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(node["name"].text.isEmpty ? key : node["name"].text).font(.headline)
                        Text(node["mac"].text).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                }
                if data["hyfi"]["connected_ext"].array.isEmpty { Text("暂无 Mesh 子节点").foregroundStyle(.secondary) }
            }
        }
    }
    private var dhcp: some View {
        Group {
            Section("LAN 与地址分配") {
                RouterFact(title: "DHCP", value: data["dhcpd"]["udhcpd"]["enable"].enabled ? "已开启" : "已关闭")
                RouterFact(title: "地址池起点", value: data["dhcpd"]["udhcpd"]["pool_start"].text)
                RouterFact(title: "地址池终点", value: data["dhcpd"]["udhcpd"]["pool_end"].text)
                RouterFact(title: "租期", value: RouterDisplay.duration(data["dhcpd"]["udhcpd"]["lease_time"].text))
            }
            Section("当前租约 · \(data["dhcpd"]["dhcp_clients"].array.count)") {
                ForEach(data["dhcpd"]["dhcp_clients"].rows, id: \.0) { _, lease in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(lease["hostname"].text.isEmpty ? "未命名设备" : lease["hostname"].text)
                        Text("\(lease["ip"].text) · \(lease["mac"].text)").font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                        Text("剩余租期：\(RouterDisplay.duration(lease["expires"].text))").font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                }
            }
        }
    }
    private var wireless: some View {
        let combined = data["wireless"]["wlan_bs"]["bs_enable"].enabled
        let sections = combined ? ["wlan_bs"] : ["wlan_host_2g", "wlan_host_5g"]
        return Group {
            Section { RouterFact(title: "双频合一", value: combined ? "已开启" : "已关闭") }
            ForEach(sections, id: \.self) { name in
                Section(name == "wlan_bs" ? "主 Wi-Fi" : name == "wlan_host_2g" ? "2.4 GHz" : "5 GHz") {
                    RouterFact(title: "网络名称", value: data["wireless"][name]["ssid"].text)
                    RouterFact(title: "状态", value: data["wireless"][name][name == "wlan_bs" ? "wifi_enable" : "enable"].enabled ? "已开启" : "已关闭")
                    RouterFact(title: "安全", value: data["wireless"][name]["encryption"].enabled ? "密码保护" : "开放网络")
                    if name != "wlan_bs" { RouterFact(title: "信道", value: data["wireless"][name]["channel"].text) }
                    Button("修改网络设置") { editor = .init(kind: .wifi(name), original: data["wireless"][name]) }.disabled(!ready)
                }
            }
        }
    }
    private var guest: some View {
        Section("2.4 GHz 访客网络") {
            RouterFact(title: "网络名称", value: data["guest_network"]["guest_2g"]["ssid"].text)
            RouterFact(title: "状态", value: data["guest_network"]["guest_2g"]["enable"].enabled ? "已开启" : "已关闭")
            RouterFact(title: "访问局域网", value: data["guest_network"]["guest_2g"]["accright"].enabled ? "允许" : "不允许")
            RouterFact(title: "开放时长", value: data["guest_network"]["guest_2g"]["time_limit"].enabled ? data["guest_network"]["guest_2g"]["limit_type"].text == "timeout" ? RouterDisplay.duration(data["guest_network"]["guest_2g"]["duration"].text) : "按计划" : "不限时")
            Button("修改访客网络") { editor = .init(kind: .guest, original: data["guest_network"]["guest_2g"]) }.disabled(!ready)
        }
    }
    private var upnp: some View {
        Group {
            Section {
                RouterFact(title: "UPnP", value: data["upnpd"]["config"]["enable_upnp"].enabled ? "已开启" : "已关闭")
                Button(data["upnpd"]["config"]["enable_upnp"].enabled ? "关闭 UPnP" : "开启 UPnP") {
                    confirming = .init(resource: .upnp, module: "upnpd", section: "config", fields: ["enable_upnp": data["upnpd"]["config"]["enable_upnp"].enabled ? "0" : "1"], original: data["upnpd"]["config"])
                }.disabled(!ready)
            }
            Section("动态映射 · \(data["upnpd"]["upnp_lease"].array.count)") {
                ForEach(data["upnpd"]["upnp_lease"].rows, id: \.0) { _, lease in
                    VStack(alignment: .leading, spacing: 5) {
                        Text(lease["desc"].text.isEmpty ? "自动映射" : lease["desc"].text).font(.headline)
                        Text("\(lease["proto"].text == "6" ? "TCP" : "UDP") \(lease["ext_port"].text) → \(lease["client"].text):\(lease["inner_port"].text)").font(.caption.monospaced()).textSelection(.enabled)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                }
            }
        }
    }
    private var forwardMappings: [RouterForwardMapping] { RouterForwardMapping.all(data) }
    private var forwardQuery: String { forwardSearch.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var filteredForwardMappings: [RouterForwardMapping] { forwardMappings.filter { $0.matches(forwardQuery) } }
    private var forwardWritable: Bool { ready && store.snapshot?.routerMode == true }
    private var forward: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                forwardSearchField
                RouterPanel {
                    RouterMenuRow(title: "新增端口映射", symbol: "plus", separator: false) {
                        editor = .init(kind: .forward(nil), original: .null)
                    }
                }.disabled(!forwardWritable)
                if let error = error ?? store.errors[resource] { Text(error).font(.footnote).foregroundStyle(.orange) }
                if store.snapshot?.routerMode == false { Text("虚拟服务器仅在路由模式可用。").font(.footnote).foregroundStyle(.orange) }
                if store.resources[resource] != nil && !store.freshResources.contains(resource) {
                    Text("以下为上次读取的信息，请刷新后再修改。").font(.footnote).foregroundStyle(.orange)
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("手动映射").font(.headline)
                        Spacer()
                        Text(store.resources[resource] == nil ? "未读取" : forwardQuery.isEmpty ? "\(forwardMappings.count) 条" : "\(filteredForwardMappings.count) / \(forwardMappings.count) 条")
                            .font(.caption).foregroundStyle(RouterStyle.muted)
                    }
                    RouterPanel {
                        ForEach(filteredForwardMappings) { mapping in
                            forwardRow(mapping, separator: mapping.id != filteredForwardMappings.last?.id)
                        }
                        if filteredForwardMappings.isEmpty {
                            VStack(spacing: 8) {
                                if store.busy && store.resources[resource] == nil { ProgressView("正在读取端口映射…") }
                                else {
                                    Text(store.resources[resource] == nil ? "尚未读取端口映射" : forwardQuery.isEmpty ? "还没有端口映射" : "没有匹配的映射").font(.subheadline)
                                    Text(store.resources[resource] == nil ? "请刷新并核对路由器状态" : forwardQuery.isEmpty ? "点击上方新增端口映射" : "试试端口、IP 地址或协议").font(.caption)
                                }
                            }
                            .foregroundStyle(RouterStyle.muted).frame(maxWidth: .infinity).padding(.vertical, 32)
                        }
                    }
                }
                Text("外部端口 → 局域网目标地址。\n仅展示手动映射，自动创建的规则请查看 UPnP 映射。")
                    .font(.caption).foregroundStyle(RouterStyle.muted)
                if let message = store.message { Text(message).font(.footnote).foregroundStyle(.orange) }
                if let date = store.resourceDates[resource] {
                    Text("\(store.freshResources.contains(resource) ? "已核对" : "上次读取") · \(date.formatted(date: .omitted, time: .standard))")
                        .font(.caption2).foregroundStyle(RouterStyle.muted).frame(maxWidth: .infinity)
                }
            }
            .padding(16).allowsHitTesting(!store.busy)
        }
        .background(RouterStyle.background)
        .scrollDismissesKeyboard(.interactively)
        .refreshable { await store.refresh([resource]) }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { Task { await store.refresh([resource]) } } label: { Image(systemName: "arrow.clockwise") }
                    .accessibilityLabel("刷新并核对端口映射").disabled(store.busy)
            }
        }
    }
    private var forwardSearchField: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text("搜索映射").font(.caption).foregroundStyle(RouterStyle.muted)
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(RouterStyle.muted).accessibilityHidden(true)
                    TextField("端口、IP 或协议", text: $forwardSearch).focused($forwardSearchFocused)
                        .textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("搜索端口、IP 或协议")
                }.font(.subheadline)
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(12).contentShape(Rectangle())
            .simultaneousGesture(TapGesture().onEnded { if !store.busy { forwardSearchFocused = true } })
            if !forwardSearch.isEmpty {
                Button { forwardSearch = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(RouterStyle.muted)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("清空映射搜索")
            }
        }
        .background(RouterStyle.panel, in: RoundedRectangle(cornerRadius: 12))
    }
    private func forwardRow(_ mapping: RouterForwardMapping, separator: Bool) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "arrow.left.arrow.right").font(.title3).foregroundStyle(RouterStyle.muted)
                .frame(width: 36, height: 38).background(RouterStyle.fill, in: RoundedRectangle(cornerRadius: 11))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 5) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(mapping.externalPorts).font(.subheadline.weight(.medium))
                        forwardProtocol(mapping.protocolTitle)
                    }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(mapping.externalPorts).font(.subheadline.weight(.medium))
                        forwardProtocol(mapping.protocolTitle)
                    }
                }
                Text("→ \(mapping.targetAddress)").font(.caption.monospaced()).textSelection(.enabled)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
                Text(mapping.wanTitle).font(.caption).foregroundStyle(RouterStyle.muted)
                    .lineLimit(nil).fixedSize(horizontal: false, vertical: true)
            }.frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("编辑映射", systemImage: "square.and.pencil") {
                    editor = .init(kind: .forward(mapping.id), original: mapping.original)
                }.disabled(!forwardWritable)
                Button("复制目标地址", systemImage: "doc.on.doc") { HakoClipboard.copy(mapping.targetAddress) }
                    .disabled(!mapping.hasTarget)
                Button("删除映射", systemImage: "trash", role: .destructive) {
                    confirming = .init(resource: .forward, module: "firewall", section: mapping.id, table: "redirect", fields: [:], original: mapping.original, kind: .delete, requiresRouterMode: true)
                }.disabled(!forwardWritable)
            } label: {
                Image(systemName: "ellipsis").font(.body).frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .tint(RouterStyle.text).accessibilityLabel("\(mapping.protocolTitle) 端口 \(mapping.externalPorts) 的映射操作")
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { if separator { Divider().padding(.horizontal, 14) } }
    }
    private func forwardProtocol(_ title: String) -> some View {
        Text(title).font(.caption2).foregroundStyle(RouterStyle.muted)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(RouterStyle.fill, in: RoundedRectangle(cornerRadius: 5))
    }
    private var schedules: some View {
        let reboot = resource == .maintenance, module = reboot ? "reboot_timer" : "time_switch"
        let table = reboot ? "reboot_timer_rule" : "time_switch", general = reboot ? "reboot_timer_status" : "general"
        return Group {
            Section {
                RouterFact(title: "定时总开关", value: data[module][general]["enable"].enabled ? "已开启" : "已关闭")
                RouterFact(title: "路由器时间同步", value: data[module]["clock_success"]["enable"].enabled ? "已同步" : "未同步")
                Button(data[module][general]["enable"].enabled ? "关闭所有计划" : "启用计划") {
                    confirming = .init(resource: resource, module: module, section: general, fields: ["enable": data[module][general]["enable"].enabled ? "0" : "1"], original: data[module][general])
                }.disabled(!ready || !data[module][general]["enable"].enabled && (data[module][table].array.isEmpty || !data[module]["clock_success"]["enable"].enabled))
                Button("新增计划") { editor = .init(kind: .schedule(nil), original: .null) }.disabled(!ready || data[module][table].array.count >= 4)
            }
            Section("计划 · \(data[module][table].array.count) / 4") {
                ForEach(data[module][table].rows, id: \.0) { id, row in
                    VStack(alignment: .leading, spacing: 8) {
                        Text(row["name"].text).font(.headline)
                        Text(reboot ? "\(row["reboot_time"].text) 重启" : "\(row["start_time"].text) 关闭 · \(row["end_time"].text) 恢复")
                            .font(.subheadline.monospacedDigit())
                        Text(zip(RouterScheduleDraft.dayKeys, RouterScheduleDraft.dayLabels).filter { row[$0.0].enabled }.map(\.1).joined(separator: " ")).font(.caption).foregroundStyle(.secondary)
                        HStack(spacing: 24) {
                            Button("编辑") { editor = .init(kind: .schedule(id), original: row) }
                            Button("删除", role: .destructive) { confirming = .init(resource: resource, module: module, section: id, table: table, fields: [:], original: row, kind: .delete) }
                        }.buttonStyle(.borderless).disabled(!ready)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                }
                if data[module][table].array.isEmpty { Text("暂无计划").foregroundStyle(.secondary) }
            }
            Section { Text(reboot ? "计划执行时会重启路由器并暂时中断网络。新增计划后需开启总开关。" : "计划关闭无线网络，不影响有线连接。新增计划后需开启总开关。").font(.footnote).foregroundStyle(.secondary) }
        }
    }
    private var behavior: some View {
        Group {
            if let deviceMAC {
                Section("当前设备") {
                    RouterFact(title: "MAC 地址", value: deviceMAC)
                    if data["behave_manage"]["host_rule"] == .array([]) {
                        RouterFact(title: "规则分配", value: "未分配")
                        Text("当前设备未应用儿童模式等规则模板。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
            Section("规则模板") {
                ForEach(data["behave_manage"]["template_rule"].rows, id: \.0) { _, row in
                    VStack(alignment: .leading, spacing: 7) {
                        Text(row["name"].text.isEmpty ? "规则模板" : row["name"].text).font(.headline)
                        RouterFact(title: "模板状态", value: row["enable"].enabled ? "已开启" : "已关闭")
                        RouterFact(title: "网站访问管理", value: row["web_filter_enable"].enabled ? "已开启" : "已关闭")
                        RouterFact(title: "应用访问管理", value: row["appdist_enable"].enabled ? "已开启" : "已关闭")
                    }.frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                }
            }
            Section("已分配的设备规则") {
                ForEach(data["behave_manage"]["host_rule"].rows, id: \.0) { _, row in RouterFact(title: row["name"].text, value: row["addr"].text) }
                if data["behave_manage"]["host_rule"].array.isEmpty { Text("暂无设备分配规则").foregroundStyle(.secondary) }
            }
            Section { Text("模板开启后需分配给设备才会应用。此处查看固件规则模板及设备分配；复杂上网时段与应用分类规则请在原厂页面管理。").font(.footnote).foregroundStyle(.secondary) }
        }
    }
    private var advanced: some View {
        Group {
            Section("双 WAN") {
                ForEach(data["port_manage"]["mwan"].rows, id: \.0) { key, row in RouterFact(title: key == "mwan_1" ? "WAN 1" : "WAN 2", value: row["enable"].enabled ? "已开启 · 端口 \(row["wan_phy"].text)" : "已关闭") }
            }
            Section("IPTV") {
                ForEach(data["port_manage"]["iptv"].rows, id: \.0) { key, row in RouterFact(title: key == "iptv_1" ? "IPTV 1" : "IPTV 2", value: row["enable"].enabled ? "已开启" : "已关闭") }
            }
            Section("端口聚合") { ForEach(data["port_manage"]["lag"].rows, id: \.0) { _, row in RouterFact(title: "聚合状态", value: row["enable"].enabled ? "已开启" : "已关闭") } }
            Section { Text("高级端口与工作模式修改会中断网络，当前提供只读状态。").font(.footnote).foregroundStyle(.secondary) }
        }
    }
    private var access: some View {
        Group {
            Section { RouterFact(title: "无线接入控制", value: data["wlan_access"]["config"]["enable"].enabled ? "已开启" : "已关闭") }
            Section("接入名单") {
                ForEach(data["wlan_access"]["block_list"].rows, id: \.0) { _, row in RouterFact(title: row["hostname"].text, value: row["mac"].text) }
                if data["wlan_access"]["block_list"].array.isEmpty { Text("暂无名单条目").foregroundStyle(.secondary) }
            }
            Section { Text("接入名单、信号强度与 AP 隔离请在原厂页面配置。设备的互联网访问权限可在设备详情中管理。").font(.footnote).foregroundStyle(.secondary) }
        }
    }
    private var logs: some View {
        Section("系统日志 · \(data["system"]["sys_log"].array.count)") {
            ForEach(data["system"]["sys_log"].rows.reversed(), id: \.0) { _, row in
                VStack(alignment: .leading, spacing: 5) {
                    Text(row["time"].text).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(row["msg"].text).font(.footnote).textSelection(.enabled)
                }.frame(maxWidth: .infinity, alignment: .leading)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }.alignmentGuide(.listRowSeparatorTrailing) { $0.width }
            }
        }
    }
    private var wake: some View {
        Group {
            Section {
                Button("输入 MAC 地址唤醒") { wakeEditor = true }.disabled(!store.writable)
                Text("需要设备和网卡启用 Wake-on-LAN。请求被接受不代表设备已启动。").font(.footnote).foregroundStyle(.secondary)
            }
            Section("已知有线设备") {
                ForEach((store.snapshot?.devices ?? []).filter { $0.connection == "有线" }) { device in
                    Button { waking = device.mac } label: { RouterFact(title: device.name, value: device.online ? "在线" : "发送唤醒") }.disabled(!store.writable)
                }
            }
        }
    }
    private var ddns: some View {
        Section("DDNS 状态") {
            RouterFact(title: "已登记域名数", value: data["ddns"]["ddns_status"]["domain_num"].text)
            ForEach(Array(data["ddns"]["ddns_status"]["domains"].array.enumerated()), id: \.offset) { _, domain in Text(domain.text).textSelection(.enabled) }
            Text("DDNS 账号与服务商配置请在原厂页面管理。").font(.footnote).foregroundStyle(.secondary)
        }
    }
    private var dmz: some View {
        Section("DMZ") {
            ForEach(data["firewall"]["dmz"].rows, id: \.0) { _, row in
                RouterFact(title: "状态", value: row["enable"].enabled ? "已开启" : "已关闭")
                if row["enable"].enabled { RouterFact(title: "目标 IP", value: row["dest_ip"].text) }
            }
            Text("DMZ 会扩大指定主机的网络暴露面。当前仅查看，修改请使用原厂页面。").font(.footnote).foregroundStyle(.secondary)
        }
    }
}

struct RouterWakeView: View {
    @ObservedObject var store: RouterStore
    @State private var mac = ""
    @State private var error: String?
    @State private var confirming = false
    var body: some View {
        SettingsSheet(title: "远程唤醒", hasChanges: !mac.isEmpty, isBusy: store.busy) {
            Form {
                Section {
                    RouterField(title: "目标设备 MAC 地址") {
                        TextField("02:11:22:33:44:55", text: $mac).textInputAutocapitalization(.never).autocorrectionDisabled().accessibilityLabel("目标设备 MAC 地址")
                    }
                    Text("目标设备与网卡须支持并开启网络唤醒。").font(.footnote).foregroundStyle(.secondary)
                }
                if let error { Section { Text(error).foregroundStyle(.orange) } }
                Section { Button("发送唤醒请求") { confirming = true }.buttonStyle(HakoActionButtonStyle()).disabled(!store.writable || (try? RouterAddress.mac(mac)) == nil) }
                if let message = store.message { Section { Text(message).font(.footnote) } }
            }
        }
        .alert("发送唤醒请求？", isPresented: $confirming) {
            Button("取消", role: .cancel) { }
            Button("发送") { Task { do { try await store.wake(mac: mac); error = nil } catch { self.error = error.localizedDescription } } }
        } message: { Text(mac) }
    }
}
