# 金融数据盘中监控

股票详情页依次展示报价、历史走势图、估值与业绩、价格监控和最近检查。“我的观察”和股票历史数值列表已移除。历史走势图、长期历史缓存及其增量更新方式继续沿用。

每只股票可以同时设置多个价格阈值（严格“小于”或“大于”）和当日涨跌幅阈值（严格“涨幅超过”或“跌幅超过”）。涨跌幅以当前价格相对上一交易日收盘价计算。提醒设置包含重要性（普通 / 极其重要）、频率（每个交易日一次 / 仅一次）、启用状态和备注。规则保存在 Hako 服务端，使用现有 Console DPoP 身份管理；自选仍保存在本机。

同一类型、同一方向只选择满足条件的最深阈值。例如 `<38` 与 `<35`，价格 36 选择 38，之后降至 34 再提醒 35；反弹后再次跌破不重复提醒。跌超 2% 与跌超 5% 的规则同理。每个语义阈值按标的、市场本地交易日、条件和整数阈值去重，删除重建相同规则或重启不会重置当天记录。直接命中深档时，浅档记录为已覆盖，不另发通知。重要性仅来自本次选中规则。仅提醒一次的选中与被覆盖规则都会完成；已编辑的版本不被旧检查完成。

盘中协议为版本 2，要求服务端 **0.13.0**、iOS **0.14.0** 和青龙脚本 **2.0.0** 配套更新。旧脚本不会领取新版盘中检查，需先替换脚本再启用任务。

## 执行与鉴权

青龙每分钟唤醒一次：

```text
0 * * * * *
```

执行 `python3 hako_finance_monitor.py`。脚本只使用标准库，Python 需为 3.10 或更新版本，并有系统时区数据库；缺失时安装 `tzdata`。

直接复用投资记账行情同步的 `HAKO_URL`、`HAKO_CLIENT_ID`、`HAKO_CLIENT_SECRET`。Hako 请求头为 `X-Hako-Client` 与 `Authorization: Bearer …`。在金融数据“设置 → 青龙监控 → 允许执行监控的应用”中，单独开启对应的青龙应用；行情写入权限不会自动获得这项权限。停用应用、关闭权限或轮换 Secret 会阻止后续调用。

额外环境配置：

| 配置项 | 用途 |
| --- | --- |
| `TUSHARE_TOKEN` | A 股、ETF 和港股数据权限，与行情同步复用 |
| `TWELVE_DATA_API_KEY` | 美股数据权限，与行情同步复用 |
| `HAKO_MONITOR_TUSHARE_URL` | 已配置的 Tushare JSON API 地址 |
| `HAKO_MONITOR_TWELVE_URL` | 已配置的 Twelve Data API 根地址，脚本追加 `/quote` |
| `BARK_URL` | Bark 服务根地址，脚本追加 `/push` |
| `BARK_DEVICE_KEY` | Bark 接收设备 Key，仅存青龙环境 |
| `HAKO_MONITOR_USE_PROXY` | `1` 时使用系统代理环境；默认直连 |

不在源码默认值中写入任何服务域名。环境配置、密钥和鉴权头不写日志。HTTP 不跟随重定向，以免转发凭据。

Hako 按交易日历、市场本地日期、各交易时段和夏令时分配五分钟检查轮次。每段交易时段从开盘后 5 分钟起检查；午休、休市、提前收盘后不领取，不补发已错过的轮次。必须先通过现有[交易日历接口](market-calendars.md)提供真实日历，缺失时不猜测工作日，也不领取市场查询。青龙没有业务数据库；规则、去重和任务状态均来自 Hako。

`UNIQUE(instrument_id, trade_date, slot_at)` 保证同一股票同一轮次只有一条检查。领取时冻结规则版本；一次报价同时用于价格和涨跌幅判断，不进行行情 HTTP 重试。相同 claim token 的结果回执可重试，通知、每日阈值记录与渠道任务在同一事务提交。

青龙每次最多领取 6 只股票，按最近检查时间公平分配，避免名单前部长期占用额度；同一数据源在单次运行中串行限速。多个设备或行情同步任务共用 Token 时仍共享提供方额度，股票较多或额度不足时不能保证全部股票都在五分钟内完成。

轮次结束后，未回执的任务显示“结果未确认”，不会重新获取旧轮次行情；下个有效轮次可继续检查。手动重查仅限本轮尚未过期的失败或未确认检查，仍使用冻结规则。规则新增或修改从下一次领取生效，不要求等待下个交易日。

## 行情校验

A 股使用 `rt_k` 的 `close`、`pre_close`、`trade_time`，ETF 使用 `rt_etf_k` 的对应字段；美股使用 Twelve Data `quote` 的 `close`、`previous_close` 和 `last_quote_at`。不使用美股日线起始 `timestamp` 作为最新报价时间。这些调用只在青龙领取盘中任务时发生，普通页面继续使用已公布日线。

代码、交易所、币种及价格均校验。实际报价时间必须属于任务交易日、不早于本轮前五分钟、相对检查时刻不超过五分钟，也不能在未来超过两分钟。时间缺失、停牌零价、旧交易日或行情过旧时跳过告警；不使用获取时刻冒充报价时间，不使用最近工作日数据。缺少有效昨收时仅检查价格规则，并在检查记录说明涨跌幅未检查。百分比阈值用精确整数交叉乘法比较，显示百分比保留至多六位小数，避免舍入触发边界。

[Tushare 港股实时日线](https://tushare.pro/document/2?doc_id=383)当前未返回行情日期或时间，脚本会记录“无法确认行情属于当日”。它不会把网络请求时间冒充行情时间。是否能获取有效盘中报价，还取决于各数据服务实际开通的盘中接口权限及延迟。

## 通知与回执

每次命中都保存金融通知，并进入 Hako APNs 队列。金融数据右上角 `tray.full` 入口独立于主应用的通知图标，包含未读标记、筛选、通知详情、被覆盖价位、渠道结果与检查记录。点按系统推送进入对应金融通知。

只有选中规则为“极其重要”时才创建 Bark 任务，青龙直接发送 `level=critical`。Bark 设备仍需在 iOS 允许重要警告。Bark 未配置时任务保留在 Hako，超过 15 分钟不发送陈旧警告，历史继续保留。

Hako 通知使用事务性 outbox，提交事件与渠道任务后，由后台转发到现有 APNs 持久队列；确定性消息 ID 防止跨数据库转发重试产生重复推送。渠道“已受理”只代表提供方接受，不代表设备展示或用户已读。

Bark 领取、发送、回执是独立步骤；已确认失败最多自动尝试 3 次，间隔 5 分钟。网络结果不确定或领取中断后标为“结果未确认”，不自动重复发送。金融通知详情提供需确认的手动重发入口。

## 数据库

使用独立 `<HAKO_DATABASE>.finance.sqlite`，目标 schema 为 3，不更改投资账本 schema。记录内容使用主库已有 Master Key 的 AES-GCM 加密，AAD 绑定记录身份。索引字段只保存任务身份、日期、状态、阈值整数及关联信息。价格以百万分之一为单位的整数比较，最多 6 位小数。

首次启动自动将已部署的 schema 2 升级为 3。已有规则、通知、已读状态、规则快照和渠道发送记录全部保留；原价格阈值用于后续盘中检查，已完成的一次性规则继续保持完成。历史开盘数据保留“开盘价”标签，待执行或执行中的旧开盘检查标为结果未确认，不重放旧查询。已有命中与被覆盖阈值用于初始化每日去重，避免升级当天再次发送相同告警。迁移与版本号更新在同一事务中完成，解密或关联校验失败时回滚并停止启动，不清空旧库。升级前按正常数据库备份流程同时保留库、WAL 和 Master Key。

该一次性迁移仅随服务端 0.13.0 提供，按要求在下一版本（0.13.1）移除。仍使用 schema 2 的实例须先运行 0.13.0 完成升级，后续版本只接收已升级的 schema 3；历史通知的开盘价标签继续保留。

| 表 | 作用与约束 |
| --- | --- |
| `finance_monitor_instruments` | 市场、代码、交易所确定稳定标的身份 |
| `finance_monitor_rules` | 多个阈值、重要性、频率、版本、生效日期；未删除规则的标的、方向、阈值唯一 |
| `finance_monitor_checks` | 每只股票每个五分钟轮次唯一；冻结规则、过期时间、领取身份、尝试次数、检查时价格、昨收和来源时间 |
| `finance_monitor_events` | 每次检查最多一条通知，可同时包含价格和涨跌幅的命中规则；读状态独立保存 |
| `finance_monitor_event_rules` | 选中与被覆盖规则的不可变快照、版本及覆盖关系 |
| `finance_notification_deliveries` | 每事件每渠道唯一；队列、领取凭据、尝试次数和发送结果 |
| `finance_monitor_thresholds` | 每个交易日的语义阈值去重记录，包含已覆盖阈值 |
| `finance_monitor_workers` | 使用现有应用 ID 的执行者连接时间与脚本版本 |

无市场批次表，无青龙 SQLite。备份时同时保留新库及其 SQLite WAL，并保留独立 Master Key；不要仅备份投资账本库。

## 接口

Console（现有 DPoP 认证）：

- `GET /api/v1/finance-monitor/state`：`protocolVersion: 2`、规则、最近检查、通知、执行者、推送配置状态。
- `POST /api/v1/finance-monitor/rules`：创建规则；客户端固定 ID 使创建重试可核对。
- `PUT /api/v1/finance-monitor/rules/{id}`、`DELETE …/{id}`：按 `revision` 修改或删除，冲突拒绝覆盖。
- `GET /api/v1/finance-monitor/notifications?cursor=…`、`GET …/notifications/{id}`：游标分页及单条历史。
- `POST …/notifications/read`：指定 `ids` 或已读取快照的 `through` 时间边界。
- `POST …/checks/{id}/retry`、`POST …/deliveries/{id}/retry`：显式重查与 Bark 重发。

青龙（现有应用 Client ID / Secret，加独立权限）：

- `POST /api/v1/finance-monitor/worker/checks/claim`：`{"version":"2.0.0","protocolVersion":2,"maxChecks":6}`，返回检查与缺失日历清单；每条检查含 `scheduledAt`、`expiresAt`（毫秒）及冻结规则。
- `POST …/checks/{id}/result`：领取 token、状态；成功时含 `price`、`previousClose`、`tradeDate`、`source`、`sourceTime`。`previousClose` 缺失使用空字符串；`changePercent` 由服务端计算。
- `POST …/deliveries/claim`：`{"ready":true}`，仅领取 Bark 渠道任务。
- `POST …/deliveries/{id}/result`：领取 token 与 `accepted` / `failed` / `unknown`。

失败原因使用限定错误码，不接收可能包含密钥的任意提供方错误正文。

规则协议沿用 `condition` 与 `price` 字段：`lt` / `gt` 表示价格小于 / 大于，`rise` / `fall` 表示当日涨幅 / 跌幅超过；后两者的 `price` 字段单位为百分比。阈值须大于 0、最多六位小数，跌幅阈值须小于 100。检查与通知返回 `price`、`previousClose`、`changePercent`、`quoteKind`；通知另含 `sourceTime`。
