# iOS Swift STCP visitor（实验）

入口：**设置 → 网络配置 → FRP 配置**。保存配置后可点「连接」并使用原始内网 HTTP/HTTPS URL 测试。路由器应用的「公网代理」选择 FRP / SOCKS5 时，公网操作按需连接并复用此专用会话，无需先手动连接；选择 Sora 时使用宿主现有 HTTP 代理。已登记的可信 Wi-Fi 下直连；其他子应用的网络行为不变。所选代理失败时会报错，不自动切换代理或直连。路由器设置还提供按接口与代理分组的请求耗时对比，见 [路由器子应用](router.md)。

「可信 Wi-Fi 登记」与「FRP 配置」并列放在设置的「网络配置」分组中。Wi-Fi 页只负责登记，不再嵌套 FRP 入口。

链路为专用 URLSession → `127.0.0.1` 随机端口 → Swift visitor → 官方 frps → 官方 frpc STCP 的 SOCKS5 插件 → 内网目标。回环入口提供 SOCKS5：普通通道透明转发协商；命中预建立通道时，本机校验宿主保存的相同 SOCKS5 凭据，复用已完成远端鉴权的通道。目标 CONNECT、应用数据、URL、Host、DNS 名称及 HTTPS SNI 保持原样，不经其他 HTTP 转发服务。

## 支持范围

- 以官方 **FRP 0.72.0** 为适配和验收基线，使用其默认 v1 wire 协议。Login 的版本标识为 `0.72.0`，服务端实际版本独立校验；其他版本暂不承诺兼容，不使用宽泛版本范围。
- TCP、可选 TLS、Token 登录、带鉴权的控制心跳、STCP visitor、SOCKS5 无密码或用户名密码鉴权。TLS 默认开启，配置未指定该选项时也保持开启；明确关闭后使用非 TLS 的 TCP 连接，失败时不自动切换传输方式。
- TCP 多路复用默认开启，依据 FRP 0.72.0 的实际依赖 `fatedier/yamux v0.3.0` 帧格式实现；也可关闭。`transport.tcpMux` 必须与 frps 一致，被访问端 frpc 也须匹配该 frps 的设置。
- 每个会话最多 32 个 visitor 连接，另有一个控制流。yamux 每流接收缓冲和窗口限定为 256 KiB，发送帧至多 16 KiB，支持窗口更新、SYN/ACK、FIN、RST、Ping 和 GoAway。拒绝服务端发起的新流，因为本客户端只提供 visitor。
- 前台通过首次 SOCKS5 检查后，最多并行预建立四条 STCP + 远端 SOCKS5 已鉴权通道。每条仅使用一次，借用后按需补充；30 秒未使用即释放，空闲过期不触发持续补充，后台或断开释放全部通道及在途任务。预建立不发目标 CONNECT 或 HTTP 请求，不复用已关闭的目标连接。只在 tcpMux 开启时使用；池暂时为空但有通道正在预建立时，按先后顺序等待共享结果，并将等待计入本次请求；单个调用取消不取消其他调用。等待有独立期限；后台断开、全部预建立失败或等待超时会释放等待者。未启用多路复用时保持按需新建，已发送的业务请求不重发。
- 初次控制流等待 yamux ACK，以验证多路复用阶段；后续 visitor 流与官方 yamux 一样，在 SYN 发出后直接发送 STCP 请求，避免每个新通道额外等待一次公网往返。ACK 仍有独立的 10 秒期限，迟到的 RST、取消和会话失败仍终止对应操作。frps TCP 连接明确启用 TCP_NODELAY，减少小报文的合并等待。
- 仅前台按需使用；进入后台、断开或控制连接失效会取消请求、监听和隧道。没有后台模式、后台重连或 VPN；连接仅在前台请求开始前按需建立。

不支持 OIDC、代理注册、XTCP、UDP、QUIC/KCP、WebSocket、压缩、STCP `useEncryption=true`、TLS 客户端证书或 FRP 自定义 TLS 首字节。STCP 数据层额外加密关闭；TLS 开关只控制 iOS visitor 到 frps，被访问端 frpc 到 frps 的 TLS 由其自身配置决定。FRP 官方控制通道加密在两种模式中均保持启用。

0.72.0 源码核对：`client.go` 的 `transport.wireProtocol` 默认为 `v1`；`server/service.go` 通过 `wire.CheckMagic` 区分 v1/v2，无 v2 magic 时走 `NewV1ReadWriter`，控制连接采用 `NewCryptoReadWriter`。STCP 使用 NewVisitorConn/Resp，Token 签名为 MD5(secret + timestamp)，Login.client_id 为可选字段。golib 0.8.2 使用 1+8 字节 framing 和 PBKDF2-SHA1（salt 为 frp，64 次）/AES-128-CFB。yamux 0.3.0 为版本 0、12 字节帧头及初始 256 KiB 窗口。本实现不发送 v2 magic，也不声明 v2/AEAD/UDP 能力。

## 配置

开启「启用 TLS」时，「校验 frps 证书」默认开启：frps 必须提供系统信任的 TLS 证书，或在应用中填写单张私有 CA 的 PEM。TLS 主机名留空时沿用服务器主机；使用 IP 连接但证书为域名时应填写域名。自定义 CA 也校验证书链、有效期和主机名。标准 TLS ClientHello 要求 frps 的 `bindPort` 不与 `vhostHTTPSPort` 共用。

按用户选择关闭「校验 frps 证书」后，TLS 仍开启，允许官方 frps 自动生成的自签名、无主题/SAN 证书，不检查证书链、有效期或主机名；这与官方 frpc 未配置信任根时的 `InsecureSkipVerify` 行为一致。该模式不验证 frps 身份，页面与连接诊断均明确标注「证书校验已关闭 / 仅加密」。私有 CA 字段停用且内容保留，重新开启校验后恢复严格验证；证书失败不会自动切到此模式。选择只作用于 frps 的 Network.framework 连接，内网 HTTPS 目标仍由专用 URLSession 正常验证。

关闭「启用 TLS」后，iOS 直接使用 TCP + Token，不解析 TLS 主机名或 CA，原字段内容会保留以便再次开启。frps 必须允许非 TLS 连接（`transport.tls.force=false`，官方默认值）。只想让 iOS 使用 TCP 时，被访问端 frpc 仍可独立启用 TLS；若该端也要使用 TCP，则在其全局配置明确写 `transport.tls.enable=false`。关闭的连接不具有 TLS 的机密性，Token 鉴权不会加密代理数据；目标 HTTPS 的证书校验保持正常。

示例 frps 配置（替换占位值；不要直接复制示例密钥用于真实服务）：

```toml
bindPort = 7000
auth.method = "token"
auth.token = "<token>"
auth.additionalScopes = ["HeartBeats", "NewWorkConns"]
transport.tcpMux = true
transport.tls.force = true
transport.tls.certFile = "/path/to/server-chain.pem"
transport.tls.keyFile = "/path/to/server-key.pem"
```

示例 被访问端 frpc 配置：

```toml
serverAddr = "frps.example.com"
serverPort = 7000
user = "nas"
auth.method = "token"
auth.token = "<token>"
auth.additionalScopes = ["HeartBeats", "NewWorkConns"]
transport.tcpMux = true
transport.tls.enable = true
transport.tls.disableCustomTLSFirstByte = true
transport.tls.serverName = "frps.example.com"
transport.tls.trustedCaFile = "/path/to/trusted-root-ca.pem"

[[proxies]]
name = "socks"
type = "stcp"
secretKey = "<stcp-secret>"
allowUsers = ["ios"]
transport.useEncryption = false
transport.useCompression = false
[proxies.plugin]
type = "socks5"
username = "<socks-user>"
password = "<socks-password>"
```

对应 iOS 填写 Visitor user `ios`、完整 STCP 名称 `nas.socks`，以及对应的 Token、secretKey 和 SOCKS5 凭据。完整名称由用户明确填写，不猜测或自动添加 被访问端 user 前缀。所有配置保存在本机解锁后可访问的 Keychain 命名空间，不加入云备份；不记录协议负载、密钥或服务端原始错误文本。

官方 frpc 0.72.0 可通过 `transport.tls.useSystemCa` 使用系统 CA，或通过 `trustedCaFile` 指定 CA；示例显式使用私有信任根。iOS 默认使用自己的系统信任或指定 CA 校验主机名，用户也可明确关闭 frps 证书校验。

## 状态与故障

页面依次显示配置检查、TCP / DNS 建连、TLS 握手 / 证书验证、yamux SYN / ACK、Token 登录、服务端版本、控制心跳、本地监听、STCP 握手、远端 SOCKS5 和目标 HTTP / HTTPS。每步区分未开始、进行中、已通过、失败、未启用和已停止，并保留耗时及脱敏原因。版本不匹配单独显示服务端的有限长度数字版本，不把它误报为登录或多路复用失败。

Network.framework 在 ready 时才确认 TCP / TLS 整体就绪；证书验证回调到达后才能提前确认 TCP 已建立。回调之前超时会明确保留 TCP / TLS 尚不能单独确认的说明。默认模式验证证书链和主机名，明确关闭校验时诊断标注仅加密；诊断仅显示 Security、DNS、POSIX 或 URLSession 数字错误码及固定原因，不输出原始系统描述、URL、协议负载或服务端任意文本。已知官方 STCP 拒绝原因映射为名称未注册、secretKey 错误或 allowUsers 拒绝。

失败、主动断开、取消或进入后台均释放资源并保留本次诊断；后台断开使用独立原因说明，界面明确区分当前是否在线和过去步骤是否通过；重新连接创建全新诊断，旧回调不能覆盖新尝试。周期心跳丢失会更新心跳失败；yamux 帧错误、RST 或保活超时保留各自原因。STCP 被接受仍不代表 SOCKS5 可达，SOCKS5 鉴权通过也不代表目标可达。目标只有专用 URLSession 收到 HTTP 响应后显示实际状态码与字节数，4xx/5xx 不包装成业务成功。

连接/登录/握手及控制心跳回复限时 10 秒；控制心跳每 15 秒发送，yamux 也独立处理会话心跳。转发采用有背压的双向读取/写入；单方向 EOF 发送 FIN 并允许另一方向排空。转发空闲读取限时 90 秒、写入限时 30 秒。测试 HTTP 请求限时 20 秒、资源限时 30 秒，最多读取 1 MiB，拒绝重定向和混用其他代理路由，明确设置 `allowFailover=false`，不在代理失败后直连。

公网路由器通过主应用的 prepareConnection 等待连接准备，同一连接尝试的并发调用共享结果；单个等待者取消不会取消其他调用，后台断开或显式断开会终止等待，旧回调不能恢复已停止的尝试。已保存但断开的配置与真正未完成的配置使用不同错误。数据发送及身份校验只调用 connectionID，不建立新连接；写入发生断线时不自动重连和重发。

## 验证

在 `apps/ios` 运行 `bash scripts/test-frp.sh`。macOS 使用 CommonCrypto；Linux 测试需 Swift、OpenSSL 开发头文件与动态库。可用 `SWIFTC` 指定编译器，`FRP_OPENSSL_ROOT` 指定独立解包的 OpenSSL 开发目录。这些依赖仅用于测试，不进入 iOS App。

协议测试覆盖官方鉴权派生、NIST AES-CFB128 向量、任意分片、非法/截断帧、超时与提前取消、加密心跳丢失、STCP 拒绝、SOCKS 协商及 512 KB 双向转发/半关闭和清理。yamux 测试覆盖并发隔离、跨越初始窗口的 800 KB 传输、FIN/RST、等待 ACK 时关闭及窗口溢出。诊断故障测试还覆盖 TCP/TLS 错误、yamux ACK 超时、登录拒绝、服务端版本不匹配、首次心跳丢失、STCP 与 SOCKS5 超时、证书错误保留、取消、迟到回调和新连接状态重置；目标系统错误中的 URL 与凭据注入不会进入诊断。脚本已接入 iOS CI。

乐观开流测试确认 STCP 数据可在 ACK 之前发出、迟到 RST 仍使读取失败、无 ACK 的流独立超时并清理，以及 ACK 与数据合帧后不会被原超时误关。分阶段测试覆盖任意分片/合帧、无鉴权及密码鉴权、IPv4/域名/IPv6 CONNECT、拒绝与取消、超长输入的有界观测、日志脱敏及每连接只报告一次。本机 SOCKS5 前端单独测试错误密码及不支持的方法，失败不发目标请求。官方互操作还验证预建立池上限、闲置过期及在途断开的清理。

互操作脚本可额外传入 `--compare-swift-binary <优化前测试入口>`，此时宿主须分配 13 个端口；脚本同时启动官方 frpc 0.72.0 visitor 作为第三个候选。`--hop-delay-ms 40` 为 visitor/frps 跳点的双向传播分别加入 40 ms，允许多个报文同时在途；相同 Python SOCKS5/HTTP 客户端对三个候选各运行两批、每批 12 次新目标 TCP 请求。排除登录和初次准备时间，按 Content-Length 读取完整 HTTP 响应，保存逐次总时长、方法协商（包含按需 STCP）、密码鉴权、CONNECT、目标首字节、接收响应，以及 Swift 的独立隧道阶段日志。目标强制 `Connection: close`，不将预建立命中称为目标 HTTP 连接复用。

2026-11-29 的受控同路径验收（TLS 严格校验、tcpMux 开启、单向人工延迟 40 ms、每组 24 次）得到以下中位数：

| 候选 | 总时长 | 方法选择（含按需 STCP） | 密码鉴权 | 目标 CONNECT | 目标首字节 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 优化前 Swift | 452.9 ms | 177.6 ms | 89.8 ms | 91.5 ms | 91.9 ms |
| 官方 frpc 0.72.0 | 450.4 ms | 176.1 ms | 89.3 ms | 91.0 ms | 90.4 ms |
| 优化后 Swift | 192.9 ms | 2.4 ms | 2.3 ms | 92.7 ms | 93.7 ms |

优化后样本预建立命中 24/24，总时长中位数降低约 57%。分项中位数不能直接相加。实验使用同一客户端、相同服务端和目标，结论为协议协商等待可前移；不是 iPhone 公网实测，不承诺真实链路达到相同数值。CONNECT 和目标请求往返仍然存在。

直接入口：**路由器设置 → 请求耗时对比 → FRP 分阶段明细**。单独保留最近 200 条连接/预建立记录，包含时间、预建立就绪命中或在途等待，以及 STCP、SOCKS5、CONNECT 和目标首字节分项。Sora 请求不会产生 FRP 连接明细。此缓存独立于全局日志容量，清空耗时统计也清空此缓存，保留原始日志与配置。

本轮四条/30 秒鉴权通道与上一版两条/10 秒通道的相同链路对照（单向人工延迟 40 ms、官方 FRP 0.72.0、相同 Python 客户端、相同 `Connection: close` 目标）如下：

| 负载 | 上一版 Swift | 本轮 Swift | 官方 frpc visitor |
| --- | ---: | ---: | ---: |
| 连续请求（各 24 次） | 201.1 ms | 184.3 ms | 452.3 ms |
| 四请求并发（各 8 次） | 355.8 ms | 201.7 ms | 467.8 ms |
| 空闲 12 秒后首请求（各 2 次） | 441.8 ms | 199.7 ms | 453.0 ms |

以上为总耗时中位数。收益主要出现在并发和超过旧版 10 秒闲置期限的请求；连续已命中通道时变化较小。闲置后样本仅 2 次，用于确认协商成本，不代表 iPhone 真机公网或与 Sora 的实测结论。目标 CONNECT 和请求本身的往返仍存在。

本机日志入口仍为：**设置 → 工具 → 日志**，来源 `Hako`、级别 `信息`，也可将筛选设为全部。`FRP 分阶段耗时` 按目标 TCP 连接记录通道准备、STCP、SOCKS5 方法选择、密码鉴权、目标 CONNECT、目标数据首字节，并标明预建立命中；预建立操作另记同名日志，注明用途与其实际协商时长。在途等待通过“等待预建立完成”单列，不能称为请求前已就绪的即时命中。失败/取消保留已完成阶段和未完成阶段的等待时长。只解析有界 SOCKS5 帧结构，不记录地址、凭据或协议负载；HTTPS 首字节可能是目标 TLS 数据，不等于 HTTP 首字节。预建立命中时 STCP 在请求前完成，方法/密码阶段为本机凭据校验，避免误解为远端鉴权被关闭。

专用 URLSession 同时记录每次请求的系统总时长、连接是否复用、是否经代理、系统连接阶段、发请求至首字节及接收时间；至少 500 ms 记为「FRP 慢请求耗时」，其余记为「FRP 请求系统耗时」。可通过系统与隧道日志共同记录的**本机客户端端口**及时间关联；HTTP 日志另带固定接口与请求 ID（系统未报告端口或请求提前失败时可能无法关联）。一条目标 TCP 连接可能承载多条 HTTP 请求，不能强行一一对应。连接复用时系统可能不报告建连时间。

真实官方互操作使用 `scripts/frp-interop.py`，通过 `FRP_INTEROP_OUTPUT` 让测试脚本同时编译测试入口；传入经过校验的官方 frps/frpc 目录、测试入口、私有临时目录和由宿主持端口锁分配的 6 个未保留端口。分别运行 `--tls on`（严格校验）、`--tls off`（TCP）和 `--tls insecure`（TLS 不校验证书），每次均覆盖 tcpMux 开、关两种模式。不校验证书场景使用官方 frps 自动生成的无主题/SAN 自签名证书，明确设置不匹配的 TLS 名称，并验证重新开启校验会失败；内网 HTTPS 目标继续拒绝错误证书名称。该实验只启动临时回环服务，结束时关闭它们，不部署用户被访问端。

Windows/WSL 实验使用官方 Linux amd64 0.72.0 发布包（SHA-256 `daf719b32ca2778770bb92955e231a07414d754378b9af328aa2642862479804`，与官方 release asset digest 一致）。验收矩阵仅针对 0.72.0：TCP、严格校验 TLS、TLS 不校验证书三种模式各覆盖多路复用开和关，共六组，验证 Token/心跳鉴权、STCP、密码 SOCKS5、4 路并发 HTTP/HTTPS、800 KB 二进制上传下载、原始 Host，以及错误 Token/secretKey/SOCKS 密码/user/传输配置拒绝。不校验证书模式接受官方自动生成证书和不匹配名称，重新启用校验则拒绝；目标 HTTPS 名称错误在六组中均被拒绝。开启多路复用的模式还跨越真实 yamux 心跳周期。共 24 份 800000 字节下载哈希一致，所有临时监听端口回查均关闭。

**验证边界**：上述实验使用生产 Swift 协议/加密/多路复用/visitor 代码；Linux 的 TCP/TLS 由测试专用 POSIX/OpenSSL 适配器提供，HTTP/HTTPS 客户端为 curl。Apple Network.framework 和 URLSession SOCKS5 API 已通过 iOS SDK 类型检查，仍需在 iPhone 实际验证其运行时行为；实验结果不能替代真机专用 URLSession 或用户公网 frps/被访问端验收。

接入用户环境尚需：frps 实际版本、主机/端口、TLS 名称与 CA 信任方式、tcpMux 设置、Token、visitor user、被访问端完整 STCP 名称及 secretKey、SOCKS5 鉴权方式，以及一条内网测试 URL。凭据应通过私有渠道提供或直接在应用中填写。

## 目标 TCP 预连接的验证边界

本轮未启用目标 TCP 预连接缓存。真实官方 frps/frpc 0.72.0 实验中，内部 HTTP 目标在 1 秒空闲后关闭，等待 1.3 秒时直连能读到 EOF，而通过官方 SOCKS5 插件的 visitor 仍无法观察到 EOF；实验未发送任何 HTTP 业务字节。官方 SOCKS5 依赖只对实现 `CloseWrite` 的包装透传半关闭，而 frpc 使用的连接包装未提供该方法。因此不能仅凭 visitor 没有收到 EOF 就判定空闲目标 TCP 仍有效；将其作为新写入请求的通道会引入结果不确定的风险。当前只预建立到 SOCKS5 鉴权完成，目标 CONNECT 成功后才允许 URLSession 发 HTTP/TLS 数据，保持不重发写入的边界。

可选对照负载：`--compare-burst-width 4` 增加四个并发请求，`--compare-idle-seconds 12` 增加空闲后首次请求；分别保存分项与中位数，不混入连续请求统计。`--probe-idle-target` 是上述不发送业务数据的 EOF 传播诊断；所有实验只访问本机临时服务，结束后释放监听。

## 协议依据

- [FRP v0.72.0 发布](https://github.com/fatedier/frp/releases/tag/v0.72.0)、[消息定义](https://github.com/fatedier/frp/blob/v0.72.0/pkg/msg/msg.go)、[STCP visitor](https://github.com/fatedier/frp/blob/v0.72.0/client/visitor/visitor.go)、[服务端 v1/v2 分流及控制加密](https://github.com/fatedier/frp/blob/v0.72.0/server/service.go)、[默认 v1 配置](https://github.com/fatedier/frp/blob/v0.72.0/pkg/config/v1/client.go)。
- [连接与 TLS](https://github.com/fatedier/frp/blob/v0.72.0/client/connector.go)、[控制流加密](https://github.com/fatedier/frp/blob/v0.72.0/client/control_session.go)、[Token 鉴权](https://github.com/fatedier/frp/blob/v0.72.0/pkg/auth/token.go)。
- [golib v0.8.2 framing](https://github.com/fatedier/golib/blob/v0.8.2/msg/json/pack.go)、[AES-CFB 与 PBKDF2](https://github.com/fatedier/golib/blob/v0.8.2/crypto/encode.go)。FRP 将 salt 固定为 `frp`，v1 登录后的控制流在 TLS 内仍使用该加密格式。
- [FRP 0.72.0 实际 yamux 依赖](https://github.com/fatedier/frp/blob/v0.72.0/go.mod)、[yamux v0.3.0 协议规范](https://github.com/fatedier/yamux/blob/v0.3.0/spec.md)、[流与窗口实现](https://github.com/fatedier/yamux/blob/v0.3.0/stream.go)。
- [Apple SOCKS5 配置](https://developer.apple.com/documentation/network/proxyconfiguration)、[禁止失败直连](https://developer.apple.com/documentation/network/proxyconfiguration/allowfailover)。

- [官方 SOCKS5 依赖的连接转发/半关闭](https://github.com/armon/go-socks5/blob/e75332964ef5/request.go)、[frpc 的连接包装](https://github.com/fatedier/frp/blob/v0.72.0/pkg/util/net/conn.go)。
