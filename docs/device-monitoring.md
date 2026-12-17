# 设备管理协议 v4

单用户、多设备。Agent 是跨平台的设备代理角色，Windows 实现名为 Kage，Android 实现名为 Doppel；iOS 为 Console，服务端为 Hako 统一后端，设备管理是其中的业务模块。各端独立实现协议，不共享代码包。

iOS 首次从缓存进入设备详情时，设备在线状态显示「待确认」，并等待当前连接返回状态；缓存中的非在线值不代表设备已经离线。仅设备列表或服务端明确返回离线时，显示离线标签、重连提示及历史数据离线提示。服务器网络请求失败时转为状态待确认并展示实际连接错误，不把无法连接服务器解释为设备离线；原有数据和设备能力继续保留。

iOS 设备管理不再提供 URL 连通性检测页面及其调用；标签栏、“更多”和页面排序均不显示该项。设备能力清单及已保存的排序包含该名称时也不会重新显示检测入口。

iOS、Windows Kage 和 Android Nami 的最低版本统一由服务端 `/api/v1/version` 声明；按三段版本数值比较，达到下限即兼容，更高主次版本可用。低于要求只提示，不阻止连接或执行。连接使用 v4 认证信封；服务端只处理认证、路由和资源限制，不按业务版本或能力清单过滤消息。应用级认证与扫码登录见 [Hako 服务器认证协议](server-authentication.md)。局域网地址发现和加密数据查询见 [Agent 局域网数据查询](agent-lan.md)。

Windows 常驻进程为主 Agent 和守护进程。守护进程持有设备、代码工坊及快捷命令到服务端的连接；主进程通过当前用户专用命名管道收发数据。`query`、`action` 由主进程处理，`admin` 由守护进程处理。主进程退出或更新不会断开守护连接、终止快捷命令或影响服务管理；普通请求明确返回 `process_unavailable` / `process_disconnected`，不自动重放操作。

## 应用级身份与认证

配置、公钥登记、DPoP 登录、会话管理和 Web 扫码批准统一见 [Hako 服务器认证协议](server-authentication.md)。所有外部通信使用 HTTPS/WSS，设备接口复用主应用 Console 会话和设备签名。

## Console 设备接口

iOS 使用 `wss://<服务器>/ws/console/agents`，升级请求使用主应用的 DPoP 会话认证。收到 `{"type":"ready"}` 后可发送文本 JSON 消息，每条消息带唯一 `id`。服务端返回 `{"type":"reply","id":"…","status":200,"body":{…}}`，其中 `status` 和 `body` 沿用下表 HTTP 接口的状态与响应格式。

| 消息 `type` | 其他字段 | 对应 HTTP 接口 |
| --- | --- | --- |
| `list` | 无 | `GET /api/v1/agents` |
| `register` | `body` 为登记参数 | `POST /api/v1/agents` |
| `request` | `agentId` 和 `body`，后者为命令参数 | `POST /api/v1/agents/{id}/requests` |

服务端继续提供以下 HTTP 接口。

| 接口 | 用途 |
| --- | --- |
| `GET /api/v1/agents` | 返回 `agents` 数组：`id,name,online,lastSeen,capabilities` |
| `POST /api/v1/agents` | 登记 Agent，正文 `name,publicKeyPem`，ID 自动生成；需 Console DPoP 会话认证，成功返回 201 和 `id,keyId` |
| `POST /api/v1/agents/{id}/requests` | 转发通用动作请求，默认最多等待 10 秒 |

iOS「设备管理 → 添加 Agent」和网页登记入口只填写名称及公钥，支持粘贴或导入 Agent 导出的 RSA 公钥；添加成功立即生效并刷新设备列表，无需重启服务端。两者共用校验、持久化及并发锁。未提供或提供空 `id` 时，服务端使用密码学随机数生成 5 位唯一 ID，只含大写字母和数字，以字母开头（如 `A7K2Q`），发生重号时重新生成，并与公钥一同持久化，重启后保留；客户端使用响应中的 `id` 定位设备。接口仍接受可选的显式 `id`，格式为 `[A-Z][A-Z0-9]{0,4}`，即 1–5 位大写字母或数字且以字母开头。登记和去重在同一把锁内完成，避免并发重号。名称非空且最多 100 个 UTF-8 字节，接受单个 SPKI 或 PKCS#1 PEM RSA 2048–8192 位公钥，不接受私钥或文件路径。请求上限 16 KiB。重复公钥或显式 ID 返回 409 `duplicate_agent`，非法设备或公钥返回 400 `invalid_public_key_or_device`，存储失败返回 503 `storage_unavailable`，无法分配 ID 时返回 503 `device_id_unavailable`。iOS 在发送前拒绝私钥并校验输入；登记成功但列表刷新失败时使用响应 ID 保留新增设备并提示刷新，不再次提交。请求超时或断网时结果可能未确认，应先刷新列表。需同步更新服务端和 iOS。

## 命令与能力

设备与调用端的命名约定遵循 [Agent 命令命名规范](agent-command-naming.md)：查询使用 `query.`，操作使用 `action.`，守护进程管理命令使用 `admin.`，版本使用独立正整数 `version` 字段。CPU 与内存合为 `query.system.metrics` v1；`action.network.http.check` v1 检查 URL。普通名称为至少三段的小写点分段名称，每段以字母开头，允许字母、数字、下划线，总长最多 100 字符。设备声明的名称唯一，最多 64 项；服务端不校验这些业务约定。

`query.all` v1 由主进程实现，不加入能力清单；只汇总主进程常规查询提供器，不包含管理命令。单项调用的名称、版本和参数由设备校验。首次连接前 `capabilities: null` 表示未知，设备声明空清单为 `[]`；服务端原样保存最近成功认证的清单，离线和重启后保留，在线状态单独返回。能力清单是展示元数据，不是服务端命令白名单。

```json
{"id":"N100","name":"我的设备","online":true,"lastSeen":"2026-10-28T08:00:00Z","capabilities":[{"name":"query.system.metrics","version":1},{"name":"action.network.http.check","version":1}]}
```

设备清单不预设操作系统，也不返回固定的 `platform`；网页与 iOS 使用设备名称、在线状态和能力清单展示 Agent。移除平台字段后需同步更新服务端与 iOS。

`query.codex.usage` v1 返回本机最近 7 天每日用户发送调用数、token 用量和当前处理中会话数、项目名与显示标题，参数 `{}`。该查询包含历史统计，不参加 `query.all`，由页面独立查询；详细口径、隐私边界及缓存策略见 [Codex 用量采集](codex-usage.md)。服务端继续通用转发，无新增业务路由。

## CPU 与内存历史

Kage 主进程每秒统一采集系统指标，CPU/内存历史与 GUI、CLI 及远程实时刷新共用同一份采样，不再分别采集；无需 Console 打开页面或连接服务端。CPU 使用跨处理器组的英文 PDH 计数器，取约 1 秒窗口内的整机平均值；内存为采样时的物理内存占用。每条历史记录 24 字节，按 UTC 小时分片，先在内存积累，每 5 分钟批量原子写盘并清理滚动 7 天前的数据，包括边界小时中的过期记录。全天连续采样约 2.07 MB，七天约 14.52 MB。历史查询合并已写盘和内存样本，不会触发提前写盘；批次写盘失败时保留待写入数据并报告错误，下一批次重试。正常退出保存剩余样本，异常退出可能丢失最近约 5 分钟；写盘长期失败时未保存的时间可能更长。退出、休眠或采集失败期间不补造样本。

`query.system.metrics.history` v1 为独立按需查询，不加入 `query.all` 或实时推送；参数 `{ "rangeSeconds": 3600 }` 支持 900、1800、3600、21600、86400、604800，省略时为 3600。结果包含毫秒 Unix 时间戳 `collectedAt,from,to,lastSampleAt`（最近样本可为空）、`sampleIntervalSeconds:1`、`retentionDays:7`、`bucketSeconds`、可为空的 `samplingError` 及 `points`。每点含 `timestamp,cpuUsagePercent,cpuMaxPercent,memoryUsagePercent,memoryMaxPercent,sampleCount`，另有 `cpuSmoothedMaxPercent,memorySmoothedMaxPercent`。两个使用率为桶内平均值，两个原始 `MaxPercent` 为桶内单秒峰值；两个 `SmoothedMaxPercent` 为桶内最高的 5 秒滑动平均。滑动窗口为每次样本时刻的 `(t-5秒,t]`，按窗口内有效原始样本求平均，可跨桶和查询起点；不足 5 秒时按已有样本求平均，不跨越缺采时间补零或延长窗口。查询起点前的样本仅参与窗口预热，不计入显示桶的样本数或平均值。所有返回百分比保留最多四位小数，原始记录保持完整精度。最多返回 240 个非空桶，不插值、不补零；15 分钟、30 分钟、1 小时、6 小时、24 小时、7 天分别按 4 秒、8 秒、15 秒、90 秒、360 秒、2520 秒分组。整体平均按桶中实际样本数加权。另外可使用互斥参数 `{ "latestPoints": 240 }` 读取最近 7 天内最新的最多 240 次有效采样，按原始时间戳返回，每点一次采样、不按时间桶聚合；`from` 为首点时间（无样本时等于 `to`），`bucketSeconds` 为 1。该模式合并未写盘样本和持久记录、保留时间缺口，并在有序或乱序日文件中仅保留最新样本及必要的 5 秒预热数据。服务端沿用通用透传。

iOS 在设备详情的系统指标页显示 CPU、内存的分段平均实线曲线，不显示虚线和峰值读数。右上角时间范围下拉菜单沿用投资记账总览的样式，支持「近期趋势」、最近 15 分钟、30 分钟、1 小时、6 小时、24 小时和 7 天，默认「近期趋势」；该选项显示最近最多 240 次采样的单次值，其余时间范围显示分段平均。标题显示当前数据的整体平均值。图下说明按接口返回的 bucketSeconds 显示每点覆盖时长；长按显示对应分组的起止时间（精确到秒）、分段平均值和有效样本数，最后一段截止到当前数据末尾，不扩展到未来。进入页面、切换时间范围、手动刷新或恢复前台时读取一次历史；「实时刷新」直接复用现有实时连接推送的 CPU、内存采样，在手机端增量绘图，不再定时查询整组历史。近期趋势滚动保留最新 240 次采样，其余范围按初始分桶边界更新样本加权平均并淘汰过期桶，均最多显示 240 个点；左侧跨出时间范围的历史桶整体淘汰，不推算无法拆分的部分平均值。按采样时间去重，忽略重复和乱序事件；初始历史请求尚未返回时仍可绘制实时数据，返回后合并更新的采样，避免覆盖或重复计数。缺采段在显示时水平延续前一个有效值，收到新采样后再接上，界面不另行标注；原始历史不写入这些显示端点。有效且时间更新的实时采样会清除之前的历史查询错误；历史请求进行期间若收到新的实时采样，且失败返回时最近 5 秒内仍有新采样，则忽略该请求较晚返回的错误。无新采样、实时采样已停滞或新请求确实失败时仍显示错误；无效、重复、乱序采样不能清除错误。已被新范围或刷新替代的请求不能回写错误与加载状态。关闭实时刷新、离开页面或进入后台后停止追加。设备本机采集频率与每 5 分钟写盘的机制保持独立；设备离线时提示暂时无法读取本机历史。

## 进程资源排行

`query.system.processes` v1 参数为 `{}`，由主进程采样，加入 `query.all` 及实时推送。结果包含 `collectedAt`、`sampleWindowMs`、`processCount`、`cpuTop` 和 `memoryTop`；两个榜单各最多 10 个进程。每项含 `processId`、`processName`、`cpuUsagePercent` 和 `memoryBytes`。CPU 使用相邻两次快照的累计 CPU 时间差，除以实际采样时长及逻辑处理器数，范围为 0–100；PID 与启动时间共同识别进程，新增或复用 PID 不伪造 CPU 值。内存为采样时的工作集字节数，包含共享页面，不能直接将各进程相加当作物理内存总占用。系统进程使用原生快照读取，不逐个打开受保护进程，不上传命令行或路径。

iOS 在设备详情新增「进程」页，顶部显示系统 CPU、内存使用率，可切换 CPU 与内存前十排行，每行显示进程名、PID、CPU 百分比及内存大小。进入页面和下拉刷新随常规查询更新；勾选设备详情已有的「实时刷新」后约每秒推送新样本，离开详情或进入后台沿用原有订阅生命周期。服务端继续通用透传，不增加业务命令判断。

## Kage SSH 终端

[配对直连](agent-lan.md)模式下，手机通过已配对的设备端口与 Kage 建立加密终端，不需要 Hako 服务器在线。直连配置按配对身份隔离，首次使用需单独添加 SSH 连接。切换连接方式、重新配对或撤销配对会关闭原直连会话。服务器账号的登录状态变化不影响直连。

设备详情导航栏的终端图标打开独立的全屏工作区，不占设备页面标签。每台 Kage 可保存多个连接，包括本机 SSH、使用独立端口的 WSL 和远程服务器；`127.0.0.1` 始终指当前 Kage 设备。连接使用密码或设备上的私钥文件，私钥内容不上传。目标主机需运行允许所选账号登录的 SSH 服务，终端使用目标账号的默认 Shell。

终端支持通过 OSC 52 将远端文本直接复制到手机剪贴板，仅当前正在前台显示且仍连接的终端可以写入。内容仅保存在手机本地剪贴板，不响应远端读取剪贴板的请求。复制指令不进入终端历史重放，重新打开终端不会再次覆盖剪贴板。

每台设备最多同时运行 8 个独立终端，同一个连接可以新建多个会话。工作区右上角的按钮统一管理已保存连接和在线会话，显示已连接、当前和默认标记；新增入口只放在连接列表底部。切换会话、返回设备详情或切换设备不会断开其他会话，单独断开只关闭所选会话。App 进入后台、退出账号、切换服务端身份、客户端断线或 Kage 下线时结束相关连接。

配置按服务器、账号和设备隔离，保存在解锁时可用的 iCloud 钥匙串命名空间 `me.stackli.hako.devices.ssh.connections`。新版不读取或迁移旧单连接配置，需要重新添加。首次连接在认证前取得主机 SHA256 指纹并要求确认，保存成功后重新连接并严格校验。指纹不匹配时中止连接；清除已信任指纹需要在编辑页明确操作。测试连接完成相同的信任与认证流程，但不打开 Shell。

终端识别当前未结束行中的 sudo、SSH 和常见中英文密码提示，显示手动输入密码按钮。凭据按连接、主机、端口、账号和已验证指纹匹配；无法确定账号或提示指向其他主机时，由用户明确设置对应凭据。提示变化、开始手动输入或会话结束后按钮失效。新密码、重复密码、验证码和私钥口令提示不使用账号密码辅助；保存凭据不会自动发送，点击按钮才将密码和回车写入该会话，客户端不在终端本地回显或日志记录密码。提示识别是文本辅助，不能判断目标程序是否关闭远端回显。

### 终端传输协议 2

Console 通过 DPoP 认证访问 `GET /ws/console/agents/terminal/{id}`。Kage 在 v4 `hello` 中声明 `terminalProtocol: 2`；服务端按会话 ID 分配通道，向客户端返回 `terminal_transport_ready`。客户端发送 `{host,port,username,authentication,password,privateKeyPath,privateKeyPassphrase,fingerprint,columns,rows,probe}`，Kage 负责校验参数、读取本机私钥并使用 SSH.NET 建立 SSH。服务端只检查通道身份、帧类别、大小及并发上限，透传内容，不解析连接目标、登录凭据、主机指纹、终端输入或输出。

Agent 信封使用 `{type:"ssh_open",id}`、`{type:"ssh_data",id,kind,data}` 和 `{type:"ssh_close",id}`；`kind` 为 WebSocket 文本 1 或二进制 2，`data` 按 JSON 字节数组的 Base64 表示，单帧不超过 64 KiB，每条通道队列最多 64 帧。Kage 的终端输出按最多 4 KiB 二进制帧发送，文本帧用于状态和窗口尺寸。单通道关闭、超限或慢消费者不会关闭其他会话。

空指纹时 Kage 拒绝未固定的主机密钥，在密码认证前返回 `{"type":"ssh_host_key","fingerprint":"SHA256:…"}` 并关闭连接；确认后使用保存的指纹重新连接。指纹错误返回 `ssh_host_key_mismatch`，认证失败返回 `ssh_authentication_failed`；成功后返回 `ssh_ready`。`probe:true` 成功时返回 `ssh_tested` 并结束，不启动 Shell。

部署需配套使用服务端 0.12.0、iOS 0.12.0 和 Kage 1.7.0。版本接口声明 `terminalTransportProtocol:"2"`，候选 Kage 在安装前核对该字段；服务端尚未支持时保留原 Agent，由已有更新守护流程等待。旧终端协议不保留回退路径。

Swift 的 `device-cards` 测试组覆盖入口、连接校验和密码提示；Windows 的 `agent-ssh` 检查参数及安装前协议要求，`agent-ssh-fixture <fixture.exe>` 使用 `apps/windows/tests/ssh-fixture/main.go` 验证真实 SSH 的主机身份先于认证、密码与设备私钥登录、多 Shell 隔离和测试连接。服务端竞争检测覆盖不透明帧转发、并发上限及单会话关闭。

### Sora Web 终端

Sora「设备代理」的「终端」入口打开桌面终端工作区，左侧管理 SSH 连接，顶部切换独立会话。同一连接可以打开多个 Shell，切换会话或收起窗口保留连接；关闭标签只结束对应通道，刷新网页、退出登录或 Agent 断开后结束相关连接。Web 与 iOS 共用每台 Agent 的 8 个 SSH 会话上限。

浏览器使用同源 `GET /consilium/api/agents/{id}/terminal` WebSocket。入口验证现有管理员 Cookie、严格 Origin 和会话期限，升级后先接收 `{"csrfToken":"当前管理会话的 CSRF"}`，5 秒内验证成功才打开 Agent 通道。URL 不携带凭据。后续复用终端协议 2 的文本控制帧与二进制输入输出，经现有 Sora–Kage Agent 连接转发，不新增 Kage 公网监听或 Caddy 鉴权配置。原生 DPoP 入口保持独立。连接期间持续校验管理员及批准它的 Console 会话；实际客户端输入延长空闲期限，输出和心跳不延长。

Web 终端只提供账号密码登录。连接配置按 Sora 来源、账号和设备 ID 隔离，仅保存到当前浏览器 localStorage。密码默认只保存在当前页面内存，明确勾选「记住」后才随连接在本地保存。服务端不提供连接配置存储接口。主机、端口变化会清除原指纹，首次连接确认指纹后保存并重新连接，指纹不匹配时中止；配置在等待确认期间被编辑或删除，不覆盖新配置。测试连接使用 `probe:true`，不创建 Shell。

终端使用本地固定版本 xterm.js 6.0.0 与 FitAddon 0.11.0，许可证和 npm SHA-512 完整性记录保留在 `terminal-vendor-LICENSE.txt`，不在运行时从 CDN 加载。输入排队上限 256 KiB，按最多 4 KiB 分块，尺寸变化合并发送；未确认输入不在断线后自动重放，也不自动重建 Shell。待渲染输出超过 1 MiB 时关闭该会话，避免慢页面无限积压。终端 DOM 渲染器的动态样式仅在设备页开放，脚本仍限制同源。

`web-terminal.test.cjs` 覆盖浏览器配置隔离、凭据选择保存、指纹握手、输入和尺寸控制及断线不重放；`admin_terminal_test.go` 使用实际 WebSocket 验证鉴权、业务内容不透明转发、原生/Web 隔离、共享配额和登录撤销。`tests/run-terminal-browser.cjs` 使用真实 xterm 渲染器和确定性传输夹具检查桌面交互；运行环境需提供 Playwright 和 Chromium，可通过 `CHROME_BIN` 指定浏览器，`TERMINAL_SCREENSHOT_DIR` 指定截图目录。

## 通用设备调用

iOS 发送 WebSocket `request` 消息，原有 Console HTTP 接口 `POST /api/v1/agents/{id}/requests` 仍可用，两者使用 DPoP 认证。网页使用 `POST /consilium/api/agents/{id}/requests`，沿用 Cookie/CSRF 认证，正文上限 16 KiB。当前设备实现要求命令为 JSON 对象，包含 `method`、`version`、对象 `params`，由设备拒绝额外业务顶层字段；服务端只要求可转发的 JSON 对象信封。

```json
{"method":"query.all","version":1,"params":{}}
```

```json
{"method":"query.system.metrics","version":1,"params":{}}
```

```json
{"method":"action.network.http.check","version":1,"params":{"url":"https://example.com/"}}
```

服务端不解释命令类别、名称、版本、参数、结果和业务错误，保留未知字段及 JSON 数值精度；仅解析路由所需的对象信封和关联 ID。成功转发 HTTP 200。调用端与设备约定 `result` / `error` 二选一，并负责验证；单项命令返回直接结果，聚合返回按能力名组织的数据。服务端不对 `query.all` 添加清单或执行其他特殊处理，能力清单从设备列表读取：

```json
{"result":{"data":{"query.system.metrics":{"version":1,"result":{"cpuUsagePercent":12.3,"memoryUsagePercent":50,"memoryUsedBytes":8589934592,"memoryTotalBytes":17179869184,"sampledAt":"2026-10-28T08:00:00Z","sampleWindowMs":1000}}}}}
```

聚合每项 `result` / `error` 二选一，一项失败不影响其他项。无查询能力返回空 `data`。单项错误或聚合顶层错误使用 `{"error":{"code":"invalid_params","message":"参数无效。"}}`；错误码匹配 `[A-Za-z0-9_-]{1,80}`，消息最多 1024 UTF-8 字节。`result` 支持对象、数组、标量或 null，不丢失大整数精度。每项结果受消息大小预算约束，超限返回 `result_too_large`。

鉴权及转发失败使用状态码和 `{"error":"错误码"}`：路由信封无效 400 `invalid_request`，离线或断开 409，并发上限 429，超时 504。每设备最多 4 个待处理请求，全局最多 32 个。服务端等待 10 秒，聚合采集预算 8 秒。断线取消 Agent 连接下的任务，超时不表示请求从未执行。客户端不自动重试操作；明确鉴权失败后的会话续期不属于操作重试。

## 实时刷新

iOS 在设备详情勾选「实时刷新」后连接 `/ws/console/agents/live/{id}`，同样使用 DPoP 会话认证。服务端发送 `ready` 后，成功订阅返回 `{"type":"subscribed"}`，失败返回 `type: "error"`、`status` 和 `body`。勾选默认关闭。取消勾选、离开详情或进入后台会关闭订阅，回到前台时恢复仍勾选的订阅。设备列表在进入页面或手动刷新时使用 `GET /api/v1/agents` HTTP 查询，不进行定时轮询；详情的进入和下拉刷新仍通过共享 WebSocket 发送设备查询命令。

首个订阅触发 `{"type":"telemetry_start","id":"…"}`，末个订阅结束时发送 `telemetry_stop`，使用同一个 `id`。Agent 在此期间发送 `telemetry_update`，包含订阅 `id`、设备选择推送的 `method`、`version`，以及二选一的 `result` 或 `error`。服务器按设备转发给订阅方，将 `type` 改为 `update` 并省略内部订阅 ID。并发订阅共用 Agent 的采集任务，较慢的连接按能力接收最新数据。

Windows Agent 开始订阅时采集初始数据。系统指标约每秒上报一次，监听端口每 10 秒上报一次。Codex 每秒检查本机任务状态，发现任务开始或结束时重新采集并上报。短任务在两次检查之间结束时，完成记录也会触发上报。其他能力按需调用。上报内容与节奏由 Agent 决定。

### 系统指标、网络与磁盘速率

`query.system.metrics` v1 在原有 CPU、内存与采样时间字段外增加可选的 `network` 对象：

```json
{"available":true,"downloadBytesPerSecond":3072,"uploadBytesPerSecond":1536,"interfaceCount":2,"message":null}
```

Windows Agent 在约 1 秒采样窗口前后读取 `GetIfTable2` 的 64 位收发字节计数器，逐网卡求差后按实际经过时间计算 B/s，再汇总物理网卡；包含局域网流量，不等同于互联网测速。排除回环、隧道、过滤与非物理接口，避免虚拟网络层重复计数。正常空闲返回 0；无法读取、没有符合条件的网卡、网卡增减或计数器重置时，`available: false`、两个速率为 null，并通过 `message` 说明，CPU 与内存继续显示。只在本地或远程请求采样时读取，不后台累积或保存流量，不提供今日累计流量。无需新增服务端路由或命令版本。iOS 对缺少该字段的 Agent 提示更新；网络字段格式错误时仅提示网络数据异常，不丢弃有效的 CPU / 内存数据。

`query.system.metrics` v1 也可包含 `disk`。其中 `volumes` 列出已就绪的固定盘符卷及其已用、总容量，`readBytesPerSecond` 与 `writeBytesPerSecond` 是同一采样窗口内物理磁盘的合计速度。单项速度不可用时返回 null，空闲时返回 0。磁盘数据缺失时，已有的 CPU、内存和网卡指标照常显示。 [Windows 物理磁盘性能计数器](https://learn.microsoft.com/en-us/windows-server/storage/storage-spaces/performance-history-for-drives)

### Agent 版本信息

设备管理配置页按所选设备调用 `admin.agent.versions` v1，参数为 `{}`。守护进程返回 `currentVersion`、`currentBuild`、`latestVersion`、`latestBuildId`、`latestCheckedAt` 和 `latestCheckState`，无需主进程运行。客户端最低版本统一由 `/api/v1/version` 的对应字段提供，Agent 版本信息不再声明固定服务端版本线。

最新版本来自守护进程配置的发布源，只查询发布元数据，不下载或安装产物。`latestCheckState` 为 `available`、`no_release` 或 `unavailable`；后两种情况下最新版本和构建号为空，不使用当前版本代替。成功检查缓存 5 分钟，查询失败缓存 30 秒。此信息属于设备管理，不加入主应用设置或服务端业务协议。

### 服务监控与手工启停

设备详情的「服务」页签（标题「服务监控」）通过 `admin.services.status` v1 由守护进程读取用户目录的 `.codex/server.json`。参数为 `{}`，独立于 `query.all`；开启实时刷新后约每 10 秒更新。每次查询重新读取文件，登记增删即时生效。Windows 本机「服务监控」和 iOS「服务」页均通过守护进程查询和执行已登记的启停命令。

登记格式为 `{"version":1,"services":[{"name":"example","port":8000,"description":"Example service","workingDirectory":"C:\\apps\\example","startCommand":"node server.js --port 8000"}]}`。`startCommand` 是 Windows 可执行文件命令行，Kage 直接创建该进程，不隐式启动 PowerShell 或 cmd。程序路径含空格时使用双引号；参数中的变量、分号、管道和重定向符不由 shell 展开。需要执行脚本时显式登记解释器，例如 `powershell.exe -NoProfile -File script.ps1`。相对程序或脚本路径以绝对 `workingDirectory` 为基准，裸程序名从 PATH 查找。命令应固定绑定登记端口，不存密码、Token 等秘密。没有启动命令的条目仍可监控。Agent 不根据脚本名猜测命令，也不在页面接收任意命令或可执行路径。

服务可登记 `"healthPath":"/health"` 指定 HTTP 健康检查路径。该字段须为以单个 `/` 开头的路径（最多 1000 字符），不能包含主机、查询参数、片段、反斜杠或控制字符。未指定时检查根路径 `/`。路径不替换登记端口或实际监听 IP，也不会在探测失败后改用其他路径。

查询返回 `collectedAt,services,warnings`。服务字段为 `name,port,description,status,processes,http,canStart,startup,canStop,shutdown`；`processes` 复用监听端口的进程结构，按登记端口匹配当前 TCP 监听者，并不验证该进程一定由登记命令启动。`http` 包含 `url,statusCode,elapsedMs,failure`；地址取自操作系统实际监听 IP，通配地址转换为相同地址族的回环地址，支持仅绑定局域网地址的服务。使用 HTTP GET、只读取响应头、不跟随重定向、不使用代理、Cookie 或登录凭据；每项检查预算 3 秒，最多 8 个 HTTP 探测并发。

`status` 为 `responding`（收到 100–499 响应）、`http_error`（5xx）、`unreachable`（仍有监听，但 HTTP 失败或超时）、`stopped`（未监听）或 `unknown`（无法确认）。401、403、404 仍表示 HTTP 服务有响应；HTTPS-only 或非 HTTP 端口可能显示探测失败，不等同于进程停止。`healthPath` 只选择检测地址，不改变状态分类；页面显示实际 HTTP 状态码，HTTP 响应不代替业务健康检查。部分 TCP 表读取失败时，未发现的服务标记未知，避免误判停机；登记文件缺失、损坏或不可读返回明确错误，不当作空列表。最多 128 项、登记文件最多 256 KiB、结果最多 48 KiB，超限显式报错。

Agent 的局域网代码工坊监听端口同时提供 `GET /health`，返回 HTTP 200、`Content-Type: application/json` 和 `{"status":"ok"}`，并禁止缓存、关闭本次 HTTP 连接。该端点仅表示本地监听服务可响应，不检查云端连接或工坊任务；沿用局域网来源及原生客户端限制。共享监听实现的独立命令执行器仍须携带任务凭据，健康路由不绕过鉴权。WebSocket 路径 `/workshop/v1` 与事件订阅路径保持原有行为。登记该局域网服务时配置 `"healthPath":"/health"`。

`admin.services.start` v1 参数为 `{"name":"example","requestId":"UUID"}`，仅在用户点击「启动服务」时调用，不参与聚合查询或实时采集。Agent 在登记表同目录持有 `server.json.lock` 独占文件句柄，重新核对登记命令、工作目录和 TCP 端口；已有监听或状态不明时不启动。程序以隐藏窗口直接运行，进程句柄和有界请求去重缓存只保存在当前守护进程内存中；不回写登记表，不持久化 PID、状态、时间或退出回执。守护进程重启后通过实际监听端口阻止重复启动，不恢复已结束操作的历史结果。标准输出和错误直接写入本机私有日志，父进程退出不关闭服务持有的日志句柄。命令及日志不通过监控接口上传。

启动响应的 `starting` 只表示命令已提交。iOS 随后查询实际端口与 HTTP 状态；命令失败、命令已结束但未监听、结果不确定分别提示。断线不终止已提交的服务，也不自动重试启动动作。通过刷新查询结果确认，不将“已提交”显示为“服务已正常运行”。服务端复用通用能力转发，无新增路由。

可选的 `stopCommand` 使用相同的直接执行规则。`admin.services.stop` v1 使用相同的 `name,requestId` 参数，页面不能传入任意命令或 PID。仅登记了关闭命令、当前端口在监听且监听信息完整时启用「关闭服务」。Agent 在持锁后重新读取登记和端口，只执行该条目自己的命令；关闭程序负责核对进程身份及停止子进程，不应按端口直接终止未经验证的程序。当前守护进程内去重重复请求，关闭未确认时阻止重新启动。`shutdown` 包含 `state,message,requestedAt`，均为内存中的当前操作结果。`stopping` 只表示已提交，最终以端口停止监听为准；未监听返回 `already_stopped`。关闭服务保留其登记与端口预留，不向配置文件回写运行状态。

### 监听端口

`query.network.listeners` v1 参数为 `{}`，支持单独调用及 `query.all`，由 Windows Agent 按需读取 TCP LISTEN 和 UDP 绑定端口（IPv4 / IPv6），不统计已连接或出站 TCP 连接。服务端沿用通用转发，不存历史，不需要新增路由。

```json
{"collectedAt":"2026-10-31T08:00:00Z","ports":[{"protocol":"TCP","port":8000,"processes":[{"processId":1234,"processName":"python","startedAt":"2026-10-30T08:00:00Z","uptimeSeconds":86400,"addresses":["0.0.0.0","::"]}]}],"warnings":[]}
```

以 `(protocol, port)` 合并端口，按端口号、协议排序；每项按 PID 保留所有进程，各进程的 `addresses` 去重，包含通配地址、具体 IP 及 IPv6 scope ID。同端口不同 IP 不生成重复端口项，TCP / UDP 同号端口独立展示，避免误把不同协议当成同一监听。

`startedAt` 为进程启动时间（UTC），`uptimeSeconds` 为采集时该进程存活的整秒数，不代表端口监听时长；刷新查询时重新采集。进程退出、权限不足时，能读取的字段继续保留，不可读的 `processName`、`startedAt`、`uptimeSeconds` 为 null，并在 `warnings` 中提示；不会仅因读不到某个进程而丢弃整个列表。部分协议或地址族读取失败时返回其余结果及提示，全部读取失败为 `sample_failed`；结果超过 48 KiB 返回 `result_too_large`，不静默截断。空 `ports` 表示采集未发现端口，须同时查看 `warnings` 是否存在部分采集失败。

进程名和启动时间优先使用 `NtQuerySystemInformation(SystemProcessInformation)` 的同一份系统进程快照，避免逐个打开系统服务进程时被权限拒绝。原生接口动态加载，检查返回链表、名称及时间边界；不可用或布局无效时回退逐进程读取。该接口布局参考 [.NET 的进程快照结构](https://github.com/dotnet/runtime/blob/main/src/libraries/Common/src/Interop/Windows/NtDll/Interop.SYSTEM_PROCESS_INFORMATION.cs)，兼容性边界见 [Windows 原生接口说明](https://learn.microsoft.com/en-us/windows/win32/api/winternl/nf-winternl-ntquerysysteminformation)。不使用当前时间或 Agent 启动时间代替未知的进程启动时间。

进程增加可选 `category` 字段（`system` / `user` / null），沿用 v1，按程序来源分类：使用 [QueryFullProcessImageName](https://learn.microsoft.com/en-us/windows/win32/api/winbase/nf-winbase-queryfullprocessimagenamew) 尝试读取可执行文件路径，规范化后位于 Windows 目录内的程序归系统，其他目录的程序归用户；比较完整目录边界，`Windows.old` 等相似前缀不算 Windows 目录。路径不可读取时，仅已知 Windows 核心进程名（如 System、svchost、lsass）归系统，其他有名称的程序归用户。名称及路径均不可读时为 null，暂列用户并提示。Session 0、SYSTEM 账户或管理员权限不再作为系统分类依据，因此 Python 自建服务、Clash Verge 及其后台服务均归用户。分类仅用于展示推断，不传输完整程序路径；新客户端兼容旧 Agent，缺失分类的进程暂列用户并明确提示。

Python / pythonw 进程增加可选 `launch` 对象，沿用 v1，例如 `{"kind":"script","target":"C:\\Apps\\serve-debug.py"}` 或 `{"kind":"module","target":"http.server"}`。Agent 按需读取进程启动命令，按 Windows 命令行引号规则解析，只返回脚本入口路径或 `-m` 模块名称；忽略解释器选项及脚本的其他参数，不传输完整命令、环境变量或 `-c` 代码。脚本路径保留启动时传入的绝对或相对形式，不用 Agent 的工作目录猜测绝对路径。`kind` 还可为 `inline`、`stdin`、`interactive`、`unavailable`，这几项不包含 target。启动信息读取被权限拒绝、进程已退出或接口不可用时明确返回 unavailable，不根据端口猜测脚本；其他语言的进程不返回 launch。旧客户端忽略新增字段，新客户端仍兼容旧 Agent。列表展示 `python · 脚本名` 或 `python · -m 模块`，展开可复制脚本路径或模块名称。

iOS 设备详情的「监听端口」查询卡片与 Windows 本地详情均按「用户 / 系统」排列两个 Tab，默认打开用户，显示各自端口数及空列表提示；同一端口含不同分类的进程时，每个 Tab 保留该分类的进程及地址，不修改完整采集数据。端口默认收起，展开可查看每个 PID 的进程名、启动时间、运行时长及监听 IP。网页沿用通用能力清单与 JSON 展示。Windows 原生表格式依据 [GetExtendedTcpTable](https://learn.microsoft.com/en-us/windows/win32/api/iphlpapi/nf-iphlpapi-getextendedtcptable) 与 [GetExtendedUdpTable](https://learn.microsoft.com/en-us/windows/win32/api/iphlpapi/nf-iphlpapi-getextendedudptable)。

### URL 检测

`action.network.http.check` v1 只接受 `url` 字符串，最长 2048 字符，必须是完整 HTTP/S 地址，不允许 URL 用户名密码或额外参数。允许本机、局域网、端口、路径及查询参数。Agent 使用当前运行环境网络及代理发起 GET，5 秒总超时，收到响应头后结束，不读取正文、不跟随重定向、不携带 Cookie 或系统登录凭据，正常校验 TLS 证书。URL 及结果只转发，不保存为服务器历史。

```json
{"result":{"url":"https://example.com/","reachable":true,"httpSuccess":true,"statusCode":200,"elapsedMs":183,"checkedAt":"2026-10-28T08:00:00Z","failure":null}}
```

收到任何 HTTP 响应即 `reachable: true`，只有 2xx 为 `httpSuccess: true`；3xx、401、404、500 都是可达，显示实际状态码。未收到 HTTP 响应时两项为 false，`statusCode: null`，`failure` 为 `{code,message}`，代码为 `dns_failed`、`connect_failed`、`tls_failed`、`timeout` 或 `request_failed`。目标不可达仍是正常操作结果；无效参数是业务错误，Agent 离线、断开及转发超时是 HTTP 错误。

### Git 仓库

Windows Agent 按需检查当前用户 `~/Code` 的一级子目录，列出其中的 Git 仓库和 worktree。扫描跳过 Git 元数据目录和目录链接。远程地址显示前会去除 URL 中的凭据与查询参数。仓库列表的领先和落后数使用本机远程跟踪引用。打开仓库详情或下拉刷新时，有效期内直接读取跟踪引用。成功检查远端后，Agent 按仓库和远端分支在内存中缓存一小时。

| 命令（v1） | 参数 | 结果 |
| --- | --- | --- |
| `query.git.repositories` | 首次 `{}`，后续传 `cursor` | 仓库摘要、扫描范围和 `nextCursor`，为空时扫描完成 |
| `query.git.repository` | `repository` | 该仓库的文件状态、最近待推送提交和用于确认的 `revision` |
| `action.git.commit` | `repository`、`revision`、`message`、`files`（文件索引） | 提交选中文件的当前内容，返回操作 ID |
| `action.git.push` | `repository`、`revision` | 向上游分支或 `origin` 同名分支普通推送，返回操作 ID |
| `query.git.remote` | `repository` | 获取远端分支并更新对应跟踪引用，返回操作 ID |
| `action.git.pull` | `repository`、`revision` | 快进到已确认的远端提交，返回操作 ID |
| `query.git.operation` | `operation` | `running`、`succeeded`、`failed` 或 `unknown` |

`repository` 是相对 Code 根目录的仓库标识。提交、推送和拉取分别确认。提交保留未选文件及其暂存状态，推送使用已确认的提交和目标分支。远端检查只更新跟踪引用。发现远端新提交时显示「拉取」，本地有改动或分支分叉时需先在电脑上处理。拉取会重新核对仓库状态，并快进到已确认的提交。Git 使用电脑当前用户的配置和现有凭据。Git 查询按需调用，进入系统详情时的 `query.all` 不扫描仓库。

### 构建进度

Hako iOS 通过用户配置的构建服务读取通用构建快照；服务地址、部署路径和底层构建工具由环境提供，客户端不假定本机发布工具或固定目录。接口约定见 [构建服务协议](ios/build-service.md)。

### 客户端显示

设备管理设置的「切换 Agent」分组右上角提供「编辑 / 完成」。普通状态点击设备切换当前设备；编辑状态点击任意设备打开独立的编辑 Sheet，不改变当前设备。Sheet 从服务器读取最新名称、公钥和编辑修订值，设备 ID 与连接状态只读；名称及 PEM 公钥可修改，也可导入公钥文件。未保存的修改在关闭时提示确认，保存成功后返回列表并保持编辑状态。「添加 Agent」位于同一分组底部。

编辑使用已认证的 `/ws/console/agents` 连接：`detail` 携带 `agentId`，返回 `id,name,publicKeyPem,keyId,revision`；`update` 携带同一 `agentId`，`body` 为 `name,publicKeyPem,revision`。这些消息管理服务端设备登记，不是转发给 Agent 的业务命令。保存拒绝过期修订、重复公钥及非法字段，设备 ID 与查询权限保持不变。仅修改名称不重建连接；更换公钥会清除旧能力缓存并断开旧设备及工坊连接，Agent 使用对应私钥重新认证后恢复。网络错误或取消后先重新打开编辑页核对实际保存结果，不自动重复提交。

iOS 设备列表右上角的滑杆打开「服务器与登录」，设备详情右上角的滑杆打开页面排序。详情显示设备名称、在线状态和 ID，顶部沿用运动记录的下划线标签栏。排序前五项显示在顶部，其余通过「更多」切换。长按行尾手柄拖动整行，点「完成」后按服务器、账号和设备保存顺序。能力临时消失时保留排序记录，新增能力追加到末尾。

进入详情和下拉刷新使用 `query.all` 更新常规数据，能力清单从设备列表读取，服务监控通过 `admin.services.status` 独立刷新。「Git」页首次没有缓存时自动扫描，结果按服务器、账号和设备保存在本机。之后打开页面读取缓存，点「重新扫描」才更新仓库清单。扫描失败会保留上次结果。提交与推送只在相应确认页执行。系统页并列显示最新 CPU 和内存仪表盘，下方显示实时网卡速率。Codex 保留处理中会话和最近 7 天的双轴分组柱状图，点击日期查看当天明细。未知查询以只读 JSON 显示，未知操作提示暂不支持。

网页端只识别 Agent 上报的能力清单：按清单显示名称与版本，用户选择能力、输入 JSON 对象参数，再通过通用请求接口调用，完整响应统一以 JSON 展示。网页不插入清单外命令，不内置系统指标或 URL 检测的专用逻辑、参数模板及结果字段校验。状态刷新仅更新清单与在线状态，不自动调用能力。

## Agent WebSocket

端点 `/ws/agent`，JSON 文本消息，最大 64 KiB，连接后 10 秒内完成认证。三端同步升级，无 v2 兼容层。

```json
{"type":"hello","version":4,"username":"owner","keyId":"公钥指纹","capabilities":[{"name":"query.system.metrics","version":1},{"name":"action.network.http.check","version":1}]}
```

`keyId=base64url(SHA256(SPKI_DER))`。服务端以预登记 RSA 公钥验证身份，返回 `{"type":"challenge","payload":"标准 Base64"}`。payload 以 `hako-agent-auth/v4\n` 开头，绑定 origin、账号、keyId、随机数；Agent 校验绑定后用 RSA-PSS/SHA-256（salt 长度 32）签原始字节，返回 `{"type":"authenticate","signature":"标准 Base64"}`。认证并保存清单成功后返回 `type=authenticated,agentId,name`，失败以 1008 关闭。最新已认证连接替换旧连接。

服务端每 20 秒发 `{"type":"ping"}`，Agent 回复 `{"type":"pong"}`，60 秒未收到有效消息断开。Agent 接收循环与能力执行分离，最多同时执行 4 个请求，写入串行，检测不阻塞查询或心跳。

```json
{"type":"request","id":"随机请求 ID","method":"query.all","version":1,"params":{}}
```

```json
{"type":"response","id":"原请求 ID","result":{"data":{"query.system.metrics":{"version":1,"result":{"cpuUsagePercent":12.3,"memoryUsagePercent":50,"memoryUsedBytes":8589934592,"memoryTotalBytes":17179869184,"sampledAt":"2026-10-28T08:00:00Z","sampleWindowMs":1000}}}}}
```

失败使用 `{"type":"response","id":"原请求 ID","error":{"code":"invalid_params","message":"参数无效。"}}`。缺失结果、同时包含结果与错误、错误结构无效会断开连接。服务端按连接及请求 ID 隔离超时或旧连接响应，HTTP 响应移除 `type,id`，只对聚合查询附加当前执行连接的能力清单。

## Agent 升级推送

服务端 0.7.4 和 Agent 1.4.4 起，后台更新和直接安装流程均上报 `started`、`completed`、`failed` 三种升级阶段，复用已登记手机的 APNs 通道。服务端未配置推送或接收设备无效时记录实际失败状态；工坊任务通知开关不影响升级通知。

开始通知在候选程序通过兼容性和完整性检查、即将替换程序时发送。完成通知只在新 Agent 的本机接口回查通过后产生；保留手动停止状态时只说明程序文件已更新。失败通知要求查看更新记录确认恢复状态，不推断回滚或云端重连成功。

`POST /api/v1/agents/update-notifications` 接收 `username`、`keyId`、`payload` 和 `signature`。`payload` 是 UTF-8 JSON 的标准 Base64，字段为 `updateId`（UUID）、`stage`、`fromVersion`、`toVersion`、`occurredAt`（Unix 毫秒）和 `running`。签名使用已登记 Agent 的 RSA-PSS/SHA-256，签名原文为 `hako-agent-update/v1\n<服务端 origin>\n<账号>\n<keyId>\n<payload>`，PSS salt 长度为摘要长度。电脑身份和名称由服务端登记信息确定，Agent 不得指定其他电脑或推送内容。该入口不会注册或替换现有设备长连接。

守护进程将阶段事件独立持久化，在断网或进程替换后按原事件 ID 继续上报；更换服务器或账号时抑制旧事件。服务端按电脑、升级 ID 和阶段去重，超过 15 分钟的陈旧事件不提醒。接口返回持久队列的实际 `status`；`queued` 仅表示已排队，`provider_accepted` 仅表示 Apple 已接受，`unknown` 不自动重发，均不代表手机已收到或已读。推送管理页的来源显示为「Agent 升级」。

## 验证边界

Go 测试覆盖认证、重放、持久登录、轮换恢复、撤销、任意动作与嵌套 JSON 转发、大整数与 null 保真、能力清单、业务错误、旧接口移除及迟到响应隔离。Windows 检查覆盖真实指标和 DPAPI；可与 Go 服务端进行真实 C# Agent 联调。iOS 的 Secure Enclave、公钥导出、Keychain 和实际 UI 需要在 iPhone 上验收；Windows 环境跳过 iOS 编译、签名和安装。

`admin.agent.versions` v1 及 Android 状态中的 `minimumServerVersion` 信息字段保留为 `0.0.0`，表示客户端未声明固定服务端版本下限，不参与兼容性判断；客户端要求以 `/api/v1/version` 为准。
