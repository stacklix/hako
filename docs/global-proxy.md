# 全局代理

开发工具中的「全局代理」通过 `me.stackli.hako.PacketTunnel` 扩展将设备的 IPv4 / IPv6 TCP、UDP 流量交给 SOCKS5、Trojan 或 Shadowsocks 客户端。内网和公网分别维护多个客户端并各自选中一个用于连接；公网服务器独立部署，与主应用 FRP 配置无关。

自动模式沿用 Hako 的可信 Wi-Fi 名称列表及精确 UTF-8 匹配规则。没有识别到可信 Wi-Fi 时选择公网；手动选择内网或公网后固定使用该配置。隧道扩展自行监测网络，切换入口时重新建立转发并保持本次统计；离线时保留已建立的隧道、等待网络恢复。手动断开后不自动重连。SOCKS5 入口认证失败或配置无效时停止连接并显示错误，不切换其他入口。

主应用在连接前刷新网络状态，并通过本次 VPN 启动参数传递可信 Wi-Fi 判断。扩展仅在首次 Wi-Fi 名称不可用、当前路径仍为 Wi-Fi 且判断未超过 30 秒时使用该结果，随后立即消费；该结果不写入配置，不用于后续网络切换。扩展实际读到的 Wi-Fi 名称或蜂窝路径优先，避免主页已识别内网、隧道首次读取名称为空却错误选择公网。手动模式保持固定入口。

未连接时重新打开页面只恢复历史流量，不弹出历史会话保存的错误；本次启动或运行期间产生的新错误继续提示，同一会话的相同错误不重复弹出。

首次启动时，网络路径尚未就绪会最多等待 5 秒；收到可用路径后继续同一次连接，不要求再次点击。持续离线会保存并显示等待超时错误。网络就绪、用户停止或启动失败后取消对应的等待任务，旧任务不会终止后续连接；已建立隧道的离线恢复行为保持不变。

客户端列表和编辑页使用 `SettingsSheet`，默认打开当前入口的列表。新增时选择网络归属，编辑时只展示归属，不提供修改入口。删除当前选中的客户端后需要重新选择，不自动改用其他客户端。更换当前客户端或修改其连接参数会重新连接，修改名称或其他客户端不影响当前转发。连接时若入口未选中客户端，提示对应入口及选择原因；自动模式下可引导选择内网或配置可信 Wi-Fi。文本行支持整行聚焦，密码默认遮蔽。配置及统计保存在 App Group 的受数据保护文件中，首次解锁后允许扩展后台读取，并排除系统备份；密码不写入 UserDefaults、日志、VPN 配置描述或通知。新版使用独立配置文件，不导入旧的单入口 SOCKS5 配置，需要重新添加客户端；历史流量记录继续保留。

主页显示连接状态、连接时长、实际入口、上传下载速率和本次累计。右上角进入流量统计二级页面，按本次、今日、本月显示总量、上传下载、累计连接时间、趋势和入口明细。统计在扩展中按真实 IP 包字节累计，包含 IP 头部等协议开销，不等同运营商计费。每秒采样，前台通过 provider message 读取实时值；后台每 15 秒保存原子快照，切换和停止时立即保存，异常终止最多损失最后 15 秒尚未保存的记录。网络切换保留会话，手动重新连接创建新会话，小时记录继续汇总今日和本月。跨小时、跨日和跨月的流量按采样区间拆分，历史小时记录保留 62 天。

## 协议

- SOCKS5：支持无认证和用户名／密码认证。公网配置启用认证且密码非空时，在认证配置之后提示密码以明文传输；该提示不阻止保存。
- Trojan：密码认证，使用系统 TLS 和证书校验；可配置 SNI，留空时使用服务器地址。
- Shadowsocks：支持 `chacha20-ietf-poly1305`、`aes-128-gcm` 和 `aes-256-gcm`。表单先选择加密方式，再输入密码；两项须与服务端匹配。

三种协议均支持 TCP 和 UDP。实现保留 HEV 的 IP、DNS 与 TCP 处理，在隧道扩展内使用仅监听回环地址、带随机认证凭据的 SOCKS5 转发层。Trojan 使用 Network.framework，Shadowsocks 使用 CryptoKit；分帧、密钥派生和 UDP 数据报分别遵循 [Trojan 协议](https://trojan-gfw.github.io/trojan/protocol.html)及 [Shadowsocks AEAD 规范](https://shadowsocks.org/doc/aead.html)。

代理服务器自身的域名在连接建立前由手机解析。点击连接时，主应用先读取当前物理网络接口实际分配的 IPv6 地址，忽略回环、链路本地、组播、IPv4 映射及 VPN 虚拟接口地址。没有可用 IPv6 地址时直接弹窗，不保存或启动本次 VPN 连接，也不发起代理连接；VPN 授权操作完成后和扩展建连前再次检查，避免网络变化后继续连接。检测仅判断地址是否存在，不保证 IPv6 公网连通性。扩展将原域名直接交给 Network.framework，由系统按连接路径解析并选择可用地址，不先调用 `getaddrinfo` 后只连接首个结果；连接成功后读取实际远端 IP，用于隧道路由排除和协议转发。Trojan 的 SNI 与证书校验仍使用配置的服务器名称。错误提示区分 DNS、网络连接和 TLS 失败，连接等待超时保留系统报告的等待原因。此连接过程与建立代理后由服务端解析访问目标域名不同；参见 Apple 的[网络 API 选择建议](https://developer.apple.com/documentation/technotes/tn3151-choosing-the-right-networking-api)。

## 排除规则

主页的「排除规则」支持新增、编辑和删除自定义直连规则。匹配方式包括域名精确匹配、域名及其子域名、IPv4 / IPv6 地址以及 CIDR 网段；域名后缀以标签边界匹配，`example.com` 不匹配 `evil-example.com`。规则单独保存在受数据保护的 `bypass-rules.json`，不改写客户端配置。保存后通知扩展重新建立转发；现有连接可能中断。

内置规则始终启用：所有已配置代理服务器的域名及当前服务器解析地址直连；当前连接可信 Wi-Fi 时，RFC 1918 私有 IPv4、IPv4 链路本地、回环、IPv6 ULA 和链路本地地址直连。内网状态沿用可信 Wi-Fi 的实际判断，不由手动选择的内网／公网代理入口决定，切换网络时重新计算。

域名规则在 HEV 将虚拟 DNS 地址还原为域名后匹配；匹配的 TCP 请求由扩展直接连接目标，UDP 按每个数据报的目标判断，并通过有界的直连 UDP 会话发送，未命中者继续使用所选代理。IP / CIDR 规则匹配连接携带的 IP 地址，不为代理流量额外进行本地 DNS 查询。应用自带加密 DNS 或直接访问 IP 时，域名不可还原，应使用 IP / CIDR 规则。直连流量仍经过隧道转发层，继续计入现有流量统计。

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

从 `apps/ios/` 执行：

```sh
bash scripts/test-swift.sh global-proxy
python3 -m unittest discover -s Tests -p 'test_*.py'
```

全局代理测试覆盖多客户端的新增、选择、删除、归属约束、持久化、自动路由和流量统计；协议测试使用独立测试向量覆盖三种 AEAD 算法、分片、认证失败、重复 salt、截断数据及 Trojan TCP／UDP 分帧。Linux 协议测试通过 OpenSSL 测试适配器运行，需要 OpenSSL 开发头文件和库；可用 `HAKO_PROXY_OPENSSL_ROOT` 指向独立的开发文件根目录。

在 macOS，或设置了 `HAKO_IOS_SDK` 的环境中，同一测试组还会使用真实 iOS SDK 检查原生界面、配置存储和隧道协议代码。类型检查夹具仅提供宿主网络、诊断及 C 桥接层的外部契约；完整应用构建仍编译实际实现。真实服务器联通、证书验证、UDP 收发、可信 Wi-Fi 切换及锁屏行为需在设备上验收。

真机验收还需检查 VPN 授权、无认证及有认证 SOCKS5、DNS、IPv4 / IPv6、离线恢复、手动断开和统计累计。源码类型检查不替代真机网络验收。
