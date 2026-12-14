# Agent 局域网数据查询

Windows Agent 产品名称为 **Kage**，Android Agent 产品名称为 **Nami**。Windows 二进制及产品元数据显示 Kage；Android 应用 ID 和存储标识沿用既有值以支持覆盖升级。

两端新增 `query.network.lan`，版本 1，参数为 `{}`。结果字段：

| 字段 | 含义 |
| --- | --- |
| `enabled` | 是否已提供局域网数据监听 |
| `protocol` | `hako-agent-lan-v1` |
| `addresses` | 当前联网接口的 RFC1918 IPv4 地址数组 |
| `port` | 当前监听端口，关闭时为 0 |
| `token` | 32 字节随机会话密钥的标准 Base64，仅经已认证云端查询获取，不记录到日志 |

该命令属于当前状态，参加 `query.all`。历史短信、通话和操作记录继续独立分页查询，不参加聚合或 Android 实时状态订阅。Kage 的七日 Codex 用量也从 `query.all` 排除，保留独立查询；局域网实时刷新只聚合当前状态。

Kage 复用已配置的代码工坊直连端口，`DirectPort=0` 时关闭，不额外占用端口。Nami 在启用 Agent 时由 `:agent` 进程创建系统分配的端口，主进程通过私有原子文件读取监听描述；收到查询后守护进程通过私有 Binder 转给主进程。停止或重启 Agent 时关闭监听并更换会话密钥。手机 IP 与端口变化通过下一次查询重新发现。

Hako iOS 在已登录的设备管理会话内自动查询此能力，只选择与 iPhone 当前 Wi-Fi IPv4 子网匹配的地址，不需要手动抄录 IP。凭据仅在内存短期缓存，并随服务器或账号上下文切换清除。页面显示实际查询使用的「局域网直连 · IP」或「服务器转发」。直连请求失败时查询经现有云端通道继续；初次发现和凭据刷新仍需要服务器连接，不提供长期完全离线登录。

实时数据在直连时每 2 秒查询 `query.all`，不轮询历史；直连失效时切回云端实时订阅。云端订阅期间定期尝试局域网，找到可用直连后切换。`admin` 和 `action` 始终经现有通道执行，不自动重放动作。代码工坊原有直连行为独立于本协议。

## 传输

原生客户端发送 `POST /agent/v1/query`。监听只接受本机和同一局域网子网，不提供浏览器跨域调用。HTTP 正文仅包含版本和密文：`{"version":1,"payload":"<Base64>"}`。不在 URL 或 HTTP 请求头发送密钥。

请求和响应使用 AES-256-GCM，组合编码为 `12 字节随机 nonce || ciphertext || 16 字节 tag`。请求 AAD 为 UTF-8 `hako-agent-lan-v1:request`，响应 AAD 为 `hako-agent-lan-v1:response`，避免反射。每次加密使用独立随机 nonce。

解密后的请求包含 UUID `id`、Unix 毫秒 `timestamp`、`method`、正整数 `version` 与对象 `params`。服务器拒绝超过 30 秒时差的请求；两端时钟需准确。响应包含原始 `id` 和 `result` 或 `error:{code,message}`，iOS 验证关联 ID。只有 `query.` 命令可进入业务分发器。

解密正文上限 64 KiB，HTTP 密文上限 96 KiB。监听限制连接并发、读取超时与查询执行时间。无凭据、错误密钥、篡改、超期请求均不返回设备数据；任何 LAN 失败都不会关闭云端连接。

跨平台测试向量：密钥为字节 `00...1f`，nonce 为 `00...0b`，明文为 UTF-8 `LAN cross-platform test`，请求 AAD 如上。组合密文的 Base64 为 `AAECAwQFBgcICQoLC0OYO6aXrWj+bOfn0J0eAvG7p0CVCCsC7CiLRe9PkYVIZxJY51fa`。此为公开测试数据，不是实际会话密钥。

## Kage 密钥通道

Hako iOS 的密钥查看、添加、修改与删除通过已登录的服务器设备命令通道转发，不要求手机与 Kage 在同一局域网，也不依赖设备直连端口。手机到服务器和 Kage 到服务器分别由 HTTPS/WSS 保护；服务器可处理命令正文，不属于手机到 Kage 的端到端加密。设备访问鉴权与其他设备命令一致，服务端只负责通用命令透传。密钥查询仅按需执行，不进入 `query.all` 或实时遥测；列表只返回 Key 和描述。密钥仍由 Kage 在本机加密保存。

设备同时提供独立的局域网密钥接口：

已获设备访问权限的客户端通过服务器调用 `query.secrets.connection` v1，参数为 `{}`。Kage 返回一次性凭据的 `id`、`token`（32 字节标准 Base64）、局域网 `addresses` 和 `port`。凭据有效期 30 秒，在认证有效的请求执行前消费。

客户端将密钥命令发送到设备直连的 `POST /agent/v1/secrets`。请求外层为 `{version:1,ticketId,payload}`，响应外层为 `{version:1,payload}`。加密正文格式和大小限制沿用设备查询协议。请求和响应的 AES-GCM AAD 分别为 `hako-agent-lan-v1:secrets:request` 和 `hako-agent-lan-v1:secrets:response`。普通局域网查询凭据不能调用密钥命令。无论使用服务器转发还是密钥直连，若写入后连接中断，客户端刷新设备状态确认结果，避免自动重放写操作。

| v1 命令 | 参数 | 结果 |
| --- | --- | --- |
| `query.secrets.get` | `{key}` | `{key,value}` |
| `query.secrets.list` | `{}` | `[{key,description}]` |
| `action.secrets.add` | `{key,description,value}` | `{key,description}` |
| `action.secrets.update` | `{key,description,value?}`，省略 `value` 保留原值 | `{key,description}` |
| `action.secrets.delete` | `{key}` | `{deleted:true}` |
