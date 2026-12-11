# 金融数据开盘价监控

股票详情页依次展示报价、历史走势图、估值与业绩、价格监控和最近检查。“我的观察”和股票历史数值列表已移除。历史走势图、长期历史缓存及其增量更新方式继续沿用。

每只股票可以设置多个严格“小于”或“大于”的开盘价阈值。提醒设置包含重要性（普通 / 极其重要）、频率（每个符合条件的交易日 / 仅一次）、启用状态和备注。规则保存在 Hako 服务端，使用现有 Console DPoP 身份管理；自选仍保存在本机。

同方向只选择满足条件的最深价位。例如 `<38` 与 `<35`，开盘 36 选择 38，开盘 34 只选择 35，开盘恰好 35 不满足 `<35`。重要性来自选中规则，被覆盖的浅档不会提高重要性。一次提醒规则在选中或被覆盖后完成；已经编辑了版本的规则不被旧检查完成。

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

Hako 按交易日历、市场本地日期、开盘时刻与夏令时分配任务；在当天开盘后 5 分钟至收盘之间领取。必须先通过现有[交易日历接口](market-calendars.md)提供真实日历，缺失时不猜测工作日，也不领取市场查询。青龙没有业务数据库；规则、去重和任务状态均来自 Hako。

`UNIQUE(instrument_id, trade_date)` 保证每只股票每日只有一条检查。领取冻结规则版本，每个领取只调用一次行情接口，不进行行情 HTTP 重试。后续每分钟任务只领取尚未执行的股票。结果回执可使用相同 claim token 重试，事务保证不会多建通知。

领取后中断、未上报的检查超过 10 分钟展示“结果未确认”，不会自动重领。用户可在检查记录手动请求重查；已完成的检查不能重查。规则在当日检查存在后更改，从后续交易日生效。手动重查是每日一次以外的显式例外。

## 行情校验

只用当日开盘价。A 股使用 `rt_k`，场内 ETF 使用 `rt_etf_k`，美股使用 Twelve Data `quote`，这些调用只在领取开盘任务时发生，普通页面继续使用已公布日线。实际报价时间必须属于任务交易日，并且不早于开盘，也不能在未来。

代码、交易所、币种及价格均校验。时间缺失、停牌零价、旧交易日、权限不足或请求失败会留检查记录并跳过通知，不拿最近工作日的开盘价代替当日开盘价。

[Tushare 港股实时日线](https://tushare.pro/document/2?doc_id=383)当前未返回行情日期或时间，脚本会记录“无法确认行情属于当日”。它不会把网络请求时间冒充行情时间。是否能在开盘后获取数据，还取决于各数据服务实际开通的盘中接口权限及延迟。

## 通知与回执

每次命中都保存金融通知，并进入 Hako APNs 队列。金融数据右上角 `tray.full` 入口独立于主应用的通知图标，包含未读标记、筛选、通知详情、被覆盖价位、渠道结果与检查记录。点按系统推送进入对应金融通知。

只有选中规则为“极其重要”时才创建 Bark 任务，青龙直接发送 `level=critical`。Bark 设备仍需在 iOS 允许重要警告。Bark 未配置时任务保留在 Hako，超过 15 分钟不发送陈旧警告，历史继续保留。

Hako 通知使用事务性 outbox，提交事件与渠道任务后，由后台转发到现有 APNs 持久队列；确定性消息 ID 防止跨数据库转发重试产生重复推送。渠道“已受理”只代表提供方接受，不代表设备展示或用户已读。

Bark 领取、发送、回执是独立步骤；已确认失败最多自动尝试 3 次，间隔 5 分钟。网络结果不确定或领取中断后标为“结果未确认”，不自动重复发送。金融通知详情提供需确认的手动重发入口。

## 数据库

新建独立 `<HAKO_DATABASE>.finance.sqlite`，不更改投资账本 schema。记录内容使用主库已有 Master Key 的 AES-GCM 加密，AAD 绑定记录身份。索引字段只保存任务身份、日期、状态、阈值整数及关联信息。价格以百万分之一为单位的整数比较，最多 6 位小数。

| 表 | 作用与约束 |
| --- | --- |
| `finance_monitor_instruments` | 市场、代码、交易所确定稳定标的身份 |
| `finance_monitor_rules` | 多个阈值、重要性、频率、版本、生效日期；未删除规则的标的、方向、阈值唯一 |
| `finance_monitor_checks` | 每只股票每日唯一；冻结规则、领取身份、尝试次数、实际开盘价与来源时间 |
| `finance_monitor_events` | 每次检查最多一条通知，可包含上下两个方向；读状态独立保存 |
| `finance_monitor_event_rules` | 选中与被覆盖规则的不可变快照、版本及覆盖关系 |
| `finance_notification_deliveries` | 每事件每渠道唯一；队列、领取凭据、尝试次数和发送结果 |
| `finance_monitor_workers` | 使用现有应用 ID 的执行者连接时间与脚本版本 |

无市场批次表，无青龙 SQLite。备份时同时保留新库及其 SQLite WAL，并保留独立 Master Key；不要仅备份投资账本库。

## 接口

Console（现有 DPoP 认证）：

- `GET /api/v1/finance-monitor/state`：规则、最近检查、通知、执行者、推送配置状态。
- `POST /api/v1/finance-monitor/rules`：创建规则；客户端固定 ID 使创建重试可核对。
- `PUT /api/v1/finance-monitor/rules/{id}`、`DELETE …/{id}`：按 `revision` 修改或删除，冲突拒绝覆盖。
- `GET /api/v1/finance-monitor/notifications?cursor=…`、`GET …/notifications/{id}`：游标分页及单条历史。
- `POST …/notifications/read`：指定 `ids` 或已读取快照的 `through` 时间边界。
- `POST …/checks/{id}/retry`、`POST …/deliveries/{id}/retry`：显式重查与 Bark 重发。

青龙（现有应用 Client ID / Secret，加独立权限）：

- `POST /api/v1/finance-monitor/worker/checks/claim`：`{"version":"1.0.0"}`，返回检查与缺失日历清单。
- `POST …/checks/{id}/result`：领取 token、状态；成功时含实际开盘价、交易日及数据源时间。
- `POST …/deliveries/claim`：`{"ready":true}`，仅领取 Bark 渠道任务。
- `POST …/deliveries/{id}/result`：领取 token 与 `accepted` / `failed` / `unknown`。

失败原因使用限定错误码，不接收可能包含密钥的任意提供方错误正文。
