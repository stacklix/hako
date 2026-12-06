# 全局代理

开发工具中的「全局代理」通过 `me.stackli.hako.PacketTunnel` 扩展将设备的 IPv4 / IPv6 TCP、UDP 流量转交 SOCKS5。内网、公网各自保存地址、端口和可选的用户名密码；公网使用独立部署的代理服务器，与主应用 FRP 配置无关。

自动模式沿用 Hako 的可信 Wi-Fi 名称列表及精确 UTF-8 匹配规则。没有识别到可信 Wi-Fi 时选择公网；手动选择内网或公网后固定使用该配置。隧道扩展自行监测网络，切换入口时重新建立转发并保持本次统计；离线时保留已建立的隧道、等待网络恢复。手动断开后不自动重连。SOCKS5 入口认证失败或配置无效时停止连接并显示错误，不切换其他入口。

主应用在连接前刷新网络状态，并通过本次 VPN 启动参数传递可信 Wi-Fi 判断。扩展仅在首次 Wi-Fi 名称不可用、当前路径仍为 Wi-Fi 且判断未超过 30 秒时使用该结果，随后立即消费；该结果不写入配置，不用于后续网络切换。扩展实际读到的 Wi-Fi 名称或蜂窝路径优先，避免主页已识别内网、隧道首次读取名称为空却错误选择公网。手动模式保持固定入口。

未连接时重新打开页面只恢复历史流量，不弹出历史会话保存的错误；本次启动或运行期间产生的新错误继续提示，同一会话的相同错误不重复弹出。

代理设置使用 `SettingsSheet`，默认打开当前选中的入口，独立保存内网和公网配置。连接时若所选入口未配置，提示明确指出内网或公网及选择原因；仅填写内网且自动模式未识别到可信 Wi-Fi 时，引导手动选择内网或配置可信 Wi-Fi。文本行支持整行聚焦；密码默认遮蔽。配置及统计保存在 App Group 的受数据保护文件中，首次解锁后允许扩展后台读取，并排除系统备份。密码不写入 UserDefaults、日志、VPN 配置描述或通知。

主页显示连接状态、连接时长、实际入口、上传下载速率和本次累计。右上角进入流量统计二级页面，按本次、今日、本月显示总量、上传下载、累计连接时间、趋势和入口明细。统计在扩展中按真实 IP 包字节累计，包含 IP 头部等协议开销，不等同运营商计费。每秒采样，前台通过 provider message 读取实时值；后台每 15 秒保存原子快照，切换和停止时立即保存，异常终止最多损失最后 15 秒尚未保存的记录。网络切换保留会话，手动重新连接创建新会话，小时记录继续汇总今日和本月。跨小时、跨日和跨月的流量按采样区间拆分，历史小时记录保留 62 天。

## 工程与签名

- App：`me.stackli.hako`，扩展：`me.stackli.hako.PacketTunnel`，同一 Team。
- 两个 target 均启用 `packet-tunnel-provider`、App Group `group.me.stackli.hako`。
- 扩展和主应用均启用 Access Wi-Fi Information，供可信 Wi-Fi 判断使用。
- 主应用保留原推送、Family Controls 和 iCloud entitlement。
- 扩展有独立 provisioning profile；主应用新增 App Group 后须重新生成 profile。
- `Hako` target 依赖并通过 Embed App Extensions 阶段嵌入 `PacketTunnel.appex`。
- Xcode CI 签名分别使用 `IOS_PROFILE_BASE64` 和 `IOS_PACKET_TUNNEL_PROFILE_BASE64`；归档前校验两份 profile 的团队、Bundle ID、能力、设备和证书交集，并为两个 target 分别选择 profile。

GitHub Actions 的仓库 Secrets 需要同步配置：

| Secret | 内容 |
| --- | --- |
| `IOS_PROFILE_BASE64` | 重新生成、包含 App Group 的主应用 `me.stackli.hako` profile 的 Base64 |
| `IOS_PACKET_TUNNEL_PROFILE_BASE64` | 扩展 `me.stackli.hako.PacketTunnel` profile 的 Base64 |

两份 profile 使用同一套签名证书，已有 `IOS_CERTIFICATE_P12_BASE64` 和 `IOS_CERTIFICATE_PASSWORD` 可继续使用。归档与 IPA 导出均分别匹配两个 Bundle ID；只新增扩展 Secret、未更新主应用 profile 时，App Group 预检会失败。

转发采用 HevSocks5Tunnel，由本地 Swift 包 `Packages/HakoProxyCore` 以固定 URL 和 SHA-256 引入静态 XCFramework。包装层仅暴露启动和停止 C 接口。扩展通过公开 `NEPacketTunnelFlow` 与有界 datagram socket pair 桥接，不扫描系统文件描述符、不读取私有 `socket.fileDescriptor`。

系统 DNS 指向隧道内的 `198.18.0.2:53`，由内核的 mapped DNS 直接应答，将域名映射到 `198.19.0.0/16`，最多缓存 4096 个域名。连接映射地址时，内核还原原始域名，通过 SOCKS5 CONNECT 交给代理服务器解析并连接；DNS 查询不会发往公网 DNS 或 SOCKS5 UDP 中继。AAAA 查询返回空答案，域名通过映射 IPv4 地址进入 SOCKS5 后仍可由代理端选择 IPv4 或 IPv6 目标。直接访问真实 IPv4 / IPv6 地址继续按原方式转发。

因此，支持 TCP 的 SOCKS5 入口即可处理系统域名解析和 TCP 网站访问。普通 UDP（含 QUIC、游戏等）仍使用 SOCKS5 协商的中继，不覆盖中继地址，需要服务器开放可达的 UDP 中继。应用自行指定外部 DNS 或加密 DNS 的行为不属于系统 DNS 映射。

现有 xkode 0.9.6 工程预检不支持 App Extension target 依赖、Embed App Extensions 构建阶段及 C / 二进制 SwiftPM 包。完整打包需要支持这些特性的工具链；未解决该限制前不能将主应用单独构建或未签名扩展视作交付成功。

## 验证

`Tests/GlobalProxyTests.swift` 验证自动和手动入口选择、输入校验、认证字符串转义、跨日跨月流量守恒、重连累计、手动新会话和统计序列化。该测试已接入 iOS CI。

真机验收须使用包含上述能力的签名，检查 VPN 授权、无认证及有认证 SOCKS5、TCP 和 UDP 请求、DNS、IPv4 / IPv6、锁屏后台持续转发、Wi-Fi / 蜂窝切换、离线恢复、手动断开和统计累计。源码类型检查不替代真机网络验收。
