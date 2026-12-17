# 设备管理的直连与服务器转发

Windows Agent 产品名称为 **Kage**，Android Agent 产品名称为 **Nami**。Windows 二进制及产品元数据显示 Kage；Android 应用 ID 和存储标识沿用既有值以支持覆盖升级。

## 直连配对

手机的「设备管理」提供设备列表、添加和编辑入口。点设备行切换设备，点行尾的编辑按钮设置连接方式。选择「服务器转发」时，登记和编辑使用服务器账号与设备 RSA 公钥，无需直连配对。列表按服务器、账号隔离，手机独立保存的配对在服务器不可用时仍可访问。

在电脑的「服务器设置」中保存设备管理端口，生成设备管理配对码。手机从「添加 Agent → 直连配对」或已登记电脑的「编辑 → 直连 → 直连配对」进入，任选一个地址测试即可完成配对。成功后配对码失效，两种地址共用一份授权。移除手机上的配对会清除本机凭据。电脑端可撤销授权，切换到服务器转发会保留已保存的配对。

- 内网使用手动填写的完整地址，未指定设备 ID 时可在配对后读取。连接可信 Wi-Fi 时优先使用已配置的内网地址。
- 公网使用共用 HTTPS 入口，需启用公网连接。首次通过公网配对时提供电脑显示的设备 ID，登记路由 App ID 并在 Caddy 配置和应用 App Token。App ID 为 `device-<设备ID>`，保留大小写。公网 HTTP 和 WebSocket 请求都携带 `X-App-Id`、`X-App-Token`。入口须能从设备允许的网络访问设备管理端口，保留授权头、路径和 WebSocket 升级。
- 设备未登记时由 Kage 持久保存独立 ID。与服务器建立已认证连接后采用服务器分配的 ID。配对和握手在加密请求的 `params.deviceId` 中传递已知 ID，Kage 在发放凭据前核对，并在响应中返回 `deviceId`。ID 变化后按新 ID 重新配对和配置路由。

配对直连模式不要求服务器登录或在线。设备清单和能力由 Kage 直接提供，查询、服务管理、文件、密钥和 Android 操作使用独立直连请求。实时刷新按需轮询监控数据。投屏使用加密媒体通道，直连失败不会转发。SSH 终端通过设备端口直连，连接测试和终端输入输出无需服务器转发。配对授予管理本机的权限，请只配对可信手机。

- 设备端口接受 `POST /agent/v1/paired`，外层 JSON 含 `version: 1`、布尔值 `pair` 和 Base64 编码的 `payload`。每次都必须提供 `Authorization: Bearer <proof>`，其中 proof 为独立认证 Token 对 HTTP 正文原始字节计算的 HMAC-SHA256 的标准 Base64。长期 Token 不直接在 HTTP 上传输。认证通过后才解密。
- 一次性配对码为随机 8 位大写字母和数字，至少包含一种字母和一种数字，按 `ABCD-1234` 显示，3 分钟、关窗或成功使用后失效。手机明文输入，输入满 4 位立即补中划线，配对成功后隐藏输入框。配对时移除中划线并转为大写，取 UTF-8 字节 SHA-512 的前后各 32 字节作为临时 AES 密钥和认证 Token。Kage 在认证加密的 `pair` 响应中返回全新 64 字节随机凭据，前后两半分别用于加密和请求头认证。Windows 使用当前用户 DPAPI，iOS 使用本机解锁可读的钥匙串。
- 沿用下文 AES-GCM 组合格式。配对请求和响应使用 `hako-agent-lan-v1:pair:` 前缀，持久凭据使用 `hako-agent-lan-v1:paired:` 前缀，后接 `request` 或 `response`。`hello` 返回本机名称、能力和随机会话 ID。管理命令必须携带当前 `session`，时间偏差不超过 30 秒，请求 UUID 在有效窗口内只执行一次。重启和重新配对会更换会话，刷新设备即可重新获取。超时不自动重放操作。

### 配对 SSH 终端

在配对模式下，手机通过上述认证加密请求调用 `terminal.open` v1，空参数返回一次性 UUID 和独立的 32 字节随机密钥。15 秒内使用同一设备端口打开 `/agent/v1/terminal/<小写 UUID>` WebSocket，升级请求的 Bearer 签名使用配对 Token 对 `GET ` 加完整路径的 UTF-8 字节计算 HMAC-SHA256。Kage 校验签名后一次性消费凭据。撤销或替换配对会关闭已连接终端，并使未使用的凭据失效。

WebSocket 使用二进制 AES-GCM 帧，AAD 为 `hako-agent-lan-v1:terminal:<小写 UUID>:<client 或 server>:<序号>`，两个方向从 0 分别递增。解密后的首字节为 1 表示 UTF-8 控制消息，为 2 表示终端数据。手机先验证 Kage 发出的加密就绪消息，再发送 SSH 登录参数。连接测试、主机指纹校验和交互式终端共用 Kage 的 SSH 处理逻辑。直连失败不自动改经服务器发送登录信息。

## Agent 提供的局域网查询能力

两端新增 `query.network.lan`，版本 1，参数为 `{}`。结果字段：

| 字段 | 含义 |
| --- | --- |
| `enabled` | 是否已提供局域网数据监听 |
| `protocol` | `hako-agent-lan-v1` |
| `addresses` | 当前联网接口的 RFC1918 IPv4 地址数组 |
| `port` | 当前监听端口，关闭时为 0 |
| `token` | 32 字节随机会话密钥的标准 Base64，仅经已认证云端查询获取，不记录到日志 |

该命令属于当前状态，参加 `query.all`。历史短信、通话和操作记录继续独立分页查询，不参加聚合或 Android 实时状态订阅。Kage 的七日 Codex 用量也从 `query.all` 排除，保留独立查询；局域网实时刷新只聚合当前状态。

Kage 使用单独配置的设备直连端口，`DevicePort=0` 时关闭。工坊端口单独配置，两者不能使用同一个端口。Nami 在启用 Agent 时由 `:agent` 进程创建系统分配的端口，主进程通过私有原子文件读取监听描述；收到查询后守护进程通过私有 Binder 转给主进程。停止或重启 Agent 时关闭监听并更换会话密钥。手机 IP 与端口变化通过下一次查询重新发现。

Hako iOS 选择服务器转发时，命令和实时订阅均经过服务器，不使用该能力自动切换地址。选择直连时，实时数据通过直连请求刷新。网络或凭据变化会使原会话失效，已发出的操作不会在其他通道重放。

## 传输

原生客户端发送 `POST /agent/v1/query`。监听只接受本机和同一局域网子网，不提供浏览器跨域调用。HTTP 正文仅包含版本和密文：`{"version":1,"payload":"<Base64>"}`。不在 URL 或 HTTP 请求头发送密钥。

请求和响应使用 AES-256-GCM，组合编码为 `12 字节随机 nonce || ciphertext || 16 字节 tag`。请求 AAD 为 UTF-8 `hako-agent-lan-v1:request`，响应 AAD 为 `hako-agent-lan-v1:response`，避免反射。每次加密使用独立随机 nonce。

解密后的请求包含 UUID `id`、Unix 毫秒 `timestamp`、`method`、正整数 `version` 与对象 `params`。服务器拒绝超过 30 秒时差的请求；两端时钟需准确。响应包含原始 `id` 和 `result` 或 `error:{code,message}`，iOS 验证关联 ID。只有 `query.` 命令可进入业务分发器。

解密正文上限 64 KiB，HTTP 密文上限 96 KiB。监听限制连接并发、读取超时与查询执行时间。无凭据、错误密钥、篡改、超期请求均不返回设备数据；任何 LAN 失败都不会关闭云端连接。

跨平台测试向量：密钥为字节 `00...1f`，nonce 为 `00...0b`，明文为 UTF-8 `LAN cross-platform test`，请求 AAD 如上。组合密文的 Base64 为 `AAECAwQFBgcICQoLC0OYO6aXrWj+bOfn0J0eAvG7p0CVCCsC7CiLRe9PkYVIZxJY51fa`。此为公开测试数据，不是实际会话密钥。

## 服务器模式下的 Kage 密钥通道

Hako iOS 的密钥查看、添加、修改与删除通过已登录的服务器设备命令通道转发，不要求手机与 Kage 在同一局域网，也不依赖设备直连端口。手机到服务器和 Kage 到服务器分别由 HTTPS/WSS 保护；服务器可处理命令正文，不属于手机到 Kage 的端到端加密。设备访问鉴权与其他设备命令一致，服务端只负责通用命令透传。密钥查询仅按需执行，不进入 `query.all` 或实时遥测；列表只返回 Key 和描述。密钥仍由 Kage 在本机加密保存。

设备同时提供独立的局域网密钥接口：

已获设备访问权限的客户端通过服务器调用 `query.secrets.connection` v1，参数为 `{}`。Kage 返回一次性凭据的 `id`、`token`（32 字节标准 Base64）、局域网 `addresses` 和 `port`。凭据有效期 30 秒，在认证有效的请求执行前消费。

客户端将密钥命令发送到设备直连的 `POST /agent/v1/secrets`。请求外层为 `{version:1,ticketId,payload}`，响应外层为 `{version:1,payload}`。加密正文格式和大小限制沿用设备查询协议。请求和响应的 AES-GCM AAD 分别为 `hako-agent-lan-v1:secrets:request` 和 `hako-agent-lan-v1:secrets:response`。普通局域网查询凭据不能调用密钥命令。无论使用服务器转发还是密钥直连，若写入后连接中断，客户端刷新设备状态确认结果，避免自动重放写操作。

| v1 命令 | 参数 | 结果 |
| --- | --- | --- |
| `query.secrets.get` | `{key}` | `{key,value}` |
| `query.secrets.list` | `{}` | `[{key,description}]` |
| `action.secrets.add` | `{key,description,value}` | `{key,description}` |
| `action.secrets.update` | `{key,newKey?,description,value?}`，用原 `key` 定位，提供 `newKey` 时一并改名，省略 `value` 保留原值。重名返回 `secret_exists`，两条记录均保持不变 | 更新后的 `{key,description}` |
| `action.secrets.delete` | `{key}` | `{deleted:true}` |
