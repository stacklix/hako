# Sora Server

Sora 是服务端应用名称，程序为 `sora-server`，发布镜像为 `ghcr.io/stacklix/sora`。现有 `HAKO_*` 环境变量、`hako.db` 数据文件及认证协议标识继续作为稳定接口使用。客户端分别为 Hako（iOS）、Kage（Windows）和 Nami（Android）。

先了解登录方式、凭据和会话边界，可阅读[登录与身份认证总览](../../docs/login-authentication-overview.md)。

Sora 是这组应用的统一后端，使用 Go、SQLite 和 WebSocket，为主应用及各子应用提供服务，内置 `/consilium/` Web 管理控制台。服务器身份认证、会话和扫码登录属于应用级能力；设备管理与通用 Agent 请求转发是当前业务模块。设备代理（Agent）可运行在不同平台，仓库当前提供 Windows 实现；iOS 是管理客户端（Console）。服务端按需转发通用设备动作与 JSON 结果，当前 Agent 提供 CPU、内存查询，不保存历史指标。

后台入口使用拉丁文 consilium（议事、谋划），地址为 `/consilium/`，页面、资源和浏览器管理 API 均位于此命名空间。公开首页、政策页及 OIDC 授权页不提供或引用后台入口；旧 `/admin` 路径返回 404，不保留跳转。部署后使用新地址打开后台，原生客户端的认证和设备接口不受影响。

## Hako 公开页面

金融数据子应用支持[盘中价格与涨跌幅监控](../../docs/finance-monitor.md)：自选、监控规则和金融通知在独立金融库中以明文 JSON 保存，青龙默认从长桥获取 A 股、港股、美股及 ETF 的报价，各市场每段开盘 5 分钟后开始每 5 分钟检查一次，同一阈值每天最多告警一次。Hako 发送自身通知，极其重要的命中另由青龙发送 Bark Critical Alert。青龙复用行情同步应用凭据，并单独启用“执行金融监控”权限。

后端内嵌无需登录的应用介绍与政策页面，适用于 Google OAuth 品牌配置：

| Google Auth Platform 字段 | 路径 |
| --- | --- |
| Application home page | `/` |
| Application privacy policy link | `/privacy` |
| Application terms of service link | `/terms` |

将路径拼到实际配置的 `HAKO_PUBLIC_URL` 后，填写完整公网 HTTPS 地址。页面直接输出 HTML，无需 JavaScript、客户端证书或扫码登录；后台登录页也提供这三个入口。页面联系邮箱为 `xcamel@yeah.net`。公开说明与代码一起发布，部署者应核对说明和本实例实际配置相符。

首页和隐私政策说明可选的 Google Drive `drive.file` 备份用途、客户端直传、令牌保存方式、Limited Use、撤回授权和删除远端备份的区别。正式提交 Google 品牌验证前，还需在 Google Search Console 验证域名，并把该域名加入 OAuth Authorized domains。新增公开页面不会放开后台或 Console API 的认证。

## 功能概览


管理控制台的「代码工坊」（`/consilium/workshop`）通过已连接电脑上的 Codex 管理编程会话。页面提供独立的项目／会话菜单，支持电脑切换、搜索、会话历史分页、新建、归档与恢复、文字和图片输入、实时回复、排队消息的编辑／取消／立即追加、任务停止、审批与问题回答，以及模型、推理强度、速度和权限选择。项目内的「快捷命令」使用独立命令执行器，支持执行、超时、后台子进程选项、历史日志与停止。HTML 原型采用隔离的静态预览。任务和执行历史保存在电脑，网页关闭不停止任务；浏览器中的未发送草稿、附件、会话设置和命令编辑内容仅在当前页面内保留，刷新或退出登录后清除。

网页工坊沿用扫码管理登录，并通过「连接设置」填写电脑名称、Caddy 公网 HTTPS 基础地址、App ID 和 App Token。在已配对的工坊手机或 Kage 生成网页配对码，3 分钟内在连接设置输入并测试或保存。每个浏览器独立授权，可以在手机或 Kage 上按编号撤销。网页授权限定当前网页来源，凭据保存在当前浏览器，不随连接备份。反向代理需允许配对路径、请求签名头 X-Workshop-Auth、X-Workshop-Grant、X-Workshop-Computer-Id 和 X-Content-SHA256。连接配置保存在当前浏览器的 localStorage；连接设置和网页终端提供「保存配置到后台」「从后台拉取」，每次操作输入备份密码，在浏览器加解密，后台只保存密文。保存使用本次密码直接覆盖对应备份，不读取旧备份；拉取按连接 ID 整条覆盖，本地其他连接保留，不自动连接。工坊按账号备份全部连接，终端按账号和 Kage 设备分别备份；只有明确记住的 SSH 密码进入备份。测试连接会完成所请求的配对和握手，不执行任务。退出登录关闭直连并清除页面草稿，保留本机连接配置。详细封装和接口见 [网页连接加密备份](../../docs/web-connection-backups.md)。

浏览器直接向 Caddy 上游的 Agent 发起 `POST /workshop/v1/browser` JSON 请求和 `POST /workshop/v1/browser/events` 实时事件流，图片使用现有 HTTP 上传，原型使用现有 HTML 下载。请求携带 `X-App-Id`、`X-App-Token`，不携带后台 Cookie，不在 URL 中放凭据，不经过 Sora 工坊转发。写入失败不自动重放；重连先核对任务和事件游标。每次连接核对电脑身份，地址指向改变时要求重新保存。

启用前需更新 Agent，并在 iOS「容器管理 → Caddy → 监听入口」的「允许的网页来源」填写允许的 HTTPS 来源，每行一个（仅协议、域名及可选端口，无路径和末尾斜杠），预览并应用 Caddy 配置。Caddy 对匹配来源且带 `Access-Control-Request-Method` 的 OPTIONS 统一返回 204，不选择上游、不要求预检携带 App ID 或 Token；允许方法和请求头来自本次预检声明，并对实际响应统一添加跨域头。此策略覆盖入口下所有应用，无需逐应用配置；普通 OPTIONS 和实际业务请求仍按原有 App ID / Token 与路径规则鉴权和分流。URL 不附带额外路由参数。Agent 继续按已配置的 HTTPS 服务器来源校验工坊请求 Origin，原生 WebSocket 仍拒绝浏览器 Origin。

两类客户端使用配置中的唯一账号及预先登记的设备公钥：Agent 使用 RSA-PSS/SHA-256，Console 使用 Secure Enclave P-256 和 DPoP。所有已登记 Console 都是管理员，可以批准网页登录。没有密码、TOTP、管理密钥登录或公开注册入口。

### 数据管理

后台「系统管理 → 数据管理」（`/consilium/system/data`）采用三栏布局：主菜单、数据库及表、数据工作区。工作区可在「数据」和「表结构」之间切换，结构包括字段类型、NULL 约束、默认值、主键、生成列及建表和索引 SQL。支持服务端主库、通知网关、投资记账与金融数据库；未启用或尚未创建的库会显示对应状态。主库中的加密数据以 BLOB 展示，金融库中的自选和监控数据可按 JSON 文本查询。

`GET /consilium/api/system/databases` 返回带 ID 的数据库清单、表及字段结构；`POST /consilium/api/system/databases/{database}/query` 接受 `sql`、`limit` 和 `offset`，其中数据库 ID 为 `main`、`notifications`、`ledger` 或 `finance`。查询仅支持单条只读 SELECT / WITH，不执行写入、DDL、PRAGMA、ATTACH 或多语句。沿用后台 Cookie、同源与 CSRF 校验；查询执行计入用户操作。从 Sora 0.19.0 起，后台和第三方只读查询都使用 `ledger` 访问「个人账本」。原先指定 `investment` 的查询需要更新。

默认每页 100 行，可选 50 / 100 / 200 行；接口范围为 1–200 行、offset 为 0–1,000,000，执行时间最多 5 秒。结果返回列名、行数据及 `hasMore`，64 位整数以字符串返回以保留精度，BLOB 显示字节数，超长文本截断到约 8 KiB 并标记，单页内容最多 2 MiB。翻页沿用上次执行的 SQL；编辑后需重新执行。跨页期间数据可能变化，需要固定顺序时在 SQL 中指定 ORDER BY。

## 源码目录

- `cmd/sora-server/` 读取运行配置并启动 HTTP 服务。
- `internal/server/` 注册路由并处理认证、OIDC、管理 API 和设备信任。随 Go 二进制嵌入的管理页资源位于 `internal/server/web/`。
- `internal/agent/` 管理已认证的 Agent 连接、请求、遥测订阅和 SSH 通道。
- `internal/notify/` 负责通知网关。单独构建的通知前端位于 `web/notifications/`。

## Docker 部署

### 自动发布镜像到 GHCR

GitHub Actions 工作流 [Server](../../.github/workflows/server.yml) 运行服务端测试，并在 `master` 推送服务端或工作流改动、推送标签或手动运行时，将 Linux amd64 镜像发布到 `ghcr.io/stacklix/sora`。服务端 PR 运行测试。镜像发布任务使用自带的 `GITHUB_TOKEN` 和独立授予的 `packages: write` 权限。

- `master`：在 `apps/server/` 或镜像工作流有变更时发布，对比本次推送前后的提交，镜像带有 `latest`、`master` 和 `sha-<短提交号>` 标签。仅修改 iOS、Windows 或仓库级文档时跳过。
- tag：推送任意 tag 都发布，不过滤路径，镜像带有对应 tag 和 `sha-<短提交号>` 标签。tag 名中的 `/` 等字符由 Docker metadata action 转换为合法镜像标签字符。
- 手动运行：在 Actions 中执行 Run workflow，按所选分支或 tag 生成标签；选择 `master` 时也更新 `latest`。
- 删除分支或 tag 时不发布。

服务器直接拉取：

```sh
docker pull ghcr.io/stacklix/sora:latest
```

GHCR 新建包默认私有。需要匿名拉取时，在包设置中将可见性改为 Public；私有包需要先通过 `docker login ghcr.io` 登录，使用拥有该包读取权限且具有 `read:packages` scope 的 PAT（classic），通过 `--password-stdin` 传入。工作流发布使用的 `GITHUB_TOKEN` 无需手工配置该 PAT。参见 [GHCR 官方文档](https://docs.github.com/en/packages/working-with-a-github-packages-registry/working-with-the-container-registry)。

仓库的 `docker-compose.yaml` 默认使用发布镜像，容器名为 `sora`。完成下方配置初始化与 Console 公钥登记后执行 `docker compose up -d`。更新执行 `docker compose pull && docker compose up -d`。生产环境可使用 `sha-<短提交号>` 或 digest 固定版本。

服务端要求已有数据库已完成 schema 2 迁移。未迁移的实例需先用迁移版（提交 `957cbb2`）成功启动一次，再升级到当前版本。迁移版首次启动会清空旧通知库，包括微信绑定、Webhook、历史消息和后台保存的 APNs 配置。当前版本直接初始化全新数据库。

从 Sora 0.20.2 起，个人账本只打开 schema 17 的 `ledger.sqlite`，空库直接创建 schema 17。服务端不再自动升级旧账本，也不会查找或改名 `investment.sqlite`。若目录中只有旧文件，直接启动会创建空账本。

恢复旧账本前先备份数据库及其 SQLite 日志。旧文件 `investment.sqlite`（schema 14 或 15）须先用 Sora 0.19.0 完成改名和必要的结构升级。对于 schema 15 或 16 的 `ledger.sqlite`，先运行 Sora 0.20.1，确认已升级至 schema 17，核对交易、快照、支出和预算表后再启动当前版本。更早版本请按[投资记账升级说明](../../docs/investment-accounting.md)逐步处理。

主库和通知库保持 schema 2。金融库使用 schema 5，空库直接初始化，已有库仅接受 schema 5。服务端按账号同步自选股票、标签顺序和成员，内置标签规则由客户端管理，详见[金融监控说明](../../docs/finance-monitor.md)。

### 日常支出

Sora 0.20.0 与 iOS 0.18.0 配套更新。分类和标签的 `color` 统一使用六位 RGB 字符串（如 #FF9500），接受大小写十六进制字符。预设和自定义颜色由客户端管理。

个人账本在 `investment_expense_budgets` 中保存月总预算和分类预算，插入和更新时由审计触发器维护时间戳。

月支出响应的 `budget` 包含月总额 `total`（0 表示未设置）、一级分类 ID 到正整数分的映射 `categories` 和自动沿用开关 `autoRepeat`。`budgetSource` 标明实际生效的来源月份。向同一接口 POST `action=saveBudget`、当前 `revision` 和完整的 `budget`，按月份替换。清空时提交 0、空映射和关闭的开关。最多 128 个分类，每项上限 999999999 分。历史修改只影响当月，最远可设置北京时间下月。删除分类会移除对应预算，不改变总预算。

登录客户端按北京时间通过 `GET /api/v1/investment/expenses/{YYYY-MM}` 读取月明细、全量一级分类和标签及各自关联笔数。服务启动和读取空账本时不写入支出数据，首次写入时才创建版本记录。默认分类由客户端维护。支出以人民币分计，独立于投资交易、账户余额和盈亏快照。

客户端可用同一路径的 POST 提交 `action=addCategories`、当前 `revision` 和 `categories` 数组，一次新增 1 至 128 项。批内任一分类无效或 ID、分类名称冲突时整批回滚，不覆盖现有分类。成功只递增一次版本号。

从 0.19.5 起，确认支出预览时使用 `action=applyEntries`、预览时的 `revision`、可选的 `createTags` 和 1 至 50 项 `changes`。每项含唯一的支出 `id` 和 `operation`。新增（`add`）和修改（`edit`）须提供同 ID 的完整 `entry`，删除（`delete`）不带记录。允许跨月，路径月份指定返回的月账本。新标签最多 128 个且必须在本批使用。服务端校验归属及新增或修改条件，整批成功才递增一次支出版本，版本冲突返回 409。

同一路径的 POST 接受当前 `revision` 与单次操作 `action`。保存使用 `saveEntry`（entry）或 `saveCategory`、`saveTag`（label），删除使用 `deleteEntry`、`deleteCategory`、`deleteTag`（id）。保存支出时路径月份为目标月份。删除分类的 `target` 为接收分类 ID，留空转为未分类。删除标签仅移除关联。事务提交成功返回目标月份最新状态，版本冲突返回 409。

日常支出与投资交易共用个人账本 `ledger.sqlite`，按所有者隔离。支出接口单独维护版本号，投资账本全量或增量写入不会覆盖支出。备份个人账本即可覆盖支出，投资记账导出的 ZIP 也包含支出、分类、标签、关联和版本信息。不会读取或导入 0.18.7 的独立支出文件。

### 工坊配对

Kage「代码工坊」页分别生成手机和网页配对码，格式为两段各 4 位大写字母和数字，例如 `ABCD-1234`。配对码 3 分钟有效，成功配对、重新生成或关闭配对窗口后失效。客户端输入会忽略连字符和空格，并统一转为大写。

配对时以去除分隔符后的码计算 `SHA256(UTF8("hako-workshop-v1:" + code))`，仅用于这次签名和回执解密。Kage 返回 `{computerId, grant, proof}`：`grant` 是独立随机 32 字节授权，用临时密钥 AES-256-GCM 加密后按大写十六进制编码（nonce 12 字节、密文、tag 16 字节）；AAD 为 `hako-agent-lan-v1:workshop-pair:<nonce>:<computerId>`。`proof` 是临时密钥对 `paired\n<nonce>\n<computerId>\n<grant>` 的 HMAC-SHA256 大写十六进制。客户端校验回执后只保存解密后的独立授权，后续连接不再使用配对码。网页授权 ID 跟随独立授权的 SHA-256 前 16 字节计算。

此回执格式要求 Kage 1.12.0、Sora 0.18.0 和 iOS 0.16.0。不同浏览器及手机的授权独立保存，连接备份不包含授权凭据。

### 第三方应用数据库只读查询

Sora 0.17.0 将数据库只读查询授予第三方应用，Agent 查询端点、命令和权限开关已移除。管理员在 Web「第三方应用 → 配置应用权限」或 iOS 的应用编辑页开启「Sora 数据库只读查询」（`databaseReadEnabled`）；每个应用独立授权，默认关闭。已存在的 Agent 权限不会转授给应用。

应用后端通过 HTTPS 调用 `POST /api/v1/databases/query`，使用 `X-Hako-Client: <Client ID>` 和 `Authorization: Bearer <Client Secret>`，请求类型为 `application/json`。浏览器 Origin / Fetch 元数据、Console 令牌与 Agent 签名均不能替代应用鉴权；密钥仅保存在应用后端。停用应用、撤销查询权限或轮换密钥后，下一次请求按最新配置检查。

```json
{"operation":"schema"}
```

列出 `main`、`ledger`、`finance` 和 `notifications` 的实际 schema、目标版本与状态。增加 `"database":"finance"` 可仅查询指定库，包含建表 SQL、字段、约束、主键和索引。读取数据时必须明确选择数据库：

```json
{"operation":"query","database":"finance","sql":"SELECT name FROM sqlite_schema WHERE type='table' ORDER BY name","limit":100,"offset":0}
```

仅支持单条 SELECT / WITH，SQL 最多 20000 字节，每页默认 100 行、最多 200 行，offset 最大 1000000，每次执行最多 5 秒、每个应用每分钟 30 次。结果包含 `columns`、`rows`、`hasMore`、`clipped`、`limit` 和 `offset`，总大小受限，长字段可能截断。BLOB 只显示大小，不解密数据；不允许写入、PRAGMA、ATTACH、多语句或任意文件读取。未知数据库返回 404，未启用数据库返回 409，不回退到其他库。应用未获查询授权返回 403，错误、停用或已轮换凭据返回 401。权限只能由管理员修改，应用不能自行授权。


### 部署配置与启动

iOS 设置「版本信息」可读取投资数据库的实际版本与目标版本。`GET /api/v1/investment/version` 使用 Console DPoP 登录认证，只返回 `version` 与 `expectedVersion`；不需要后台浏览器会话。服务端 0.7.1 新增此只读接口，配套 iOS 0.7.1 最低要求服务端 0.7.1。

投资流水支持多行 `note` 备注（UTF-8 不超过 16 KB），随账本、增量读写和导出保留。更新已有流水时省略 `note` 保留原备注，明确提交空字符串清空备注。恢复 schema 11 的备份时，须先运行服务端 0.12.14 完成备注升级，再运行服务端 0.13.2 升级至 schema 13，再运行服务端 0.15.0 升级至 schema 14，然后运行 Sora 0.19.0 升级至 schema 15 并完成文件改名，最后用 Sora 0.20.1 升级至 schema 17，再启动当前版本。部署后通过实际数据库结构及版本接口核对 schema 17、支出及预算表、`snapshot_account_dirty_from` 及账户快照的 `*_native_raw` 列，不以镜像或发布版本号代替迁移验收。

服务端 0.13.2 与配套 iOS 支持按账户增量补算。账本响应与增量确认中的 `accountDirtyFrom` 保存各账户最早失效日期；正式行情关联到引用该标的的账户，交易变更关联原、新账户和生效日期；普通汇率变动只重算总账折算，港股通的 HKD/CNY 还会使相关人民币账户失效。账户月批通过 `snapshotBatch` 确认自身进度，总账月批等待受影响账户完成后再推进检查点；过期输入版本不能清除新失效范围。`cash_native_raw`、`holdings_native_raw` 和 `gain_native_raw` 保存未舍入的计算值，原金额字段继续按既有规则显示。旧快照不伪造精度，只在首次进入补算区间时校准一次；此后其他账户直接复用已保存的精确快照，手动全历史重算仍覆盖所有账户。先手动部署服务端，再使用配套 iOS。

以下命令从 `apps/server/` 执行，面向 Linux Docker 主机。

部署文件与示例：

```text
docker-compose.yaml
.env.example                 # 复制为 .env，填写实际应用地址（HTTPS 或局域网 HTTP）
config/server.example.json   # 配置格式示例；实际 server.json 由 init 生成
```

```sh
cp .env.example .env
# 编辑 .env，设置实际的 HAKO_PUBLIC_URL。
mkdir -p data config
docker compose pull
docker run --rm --user 0 \
  -v "$PWD/data:/app/data" \
  -v "$PWD/config:/app/config" \
  --entrypoint sh ghcr.io/stacklix/sora:latest \
  -c 'sora-server init && chown 10001:10001 /app/data /app/config /app/config/server.json && chmod 700 /app/data /app/config'
```

`init` 创建 `config/server.json`，自动生成 `masterKey`，账号默认为 `owner`，设备列表为空；已有配置文件不会被覆盖。`masterKey` 是 32 字节随机数据的 hex（十六进制）编码，共 64 个字符，读取时支持大小写，不带 `0x` 前缀，用于加密持久化业务状态和生成刷新令牌。配置与 SQLite 数据需要一起备份。

手工配置时，可运行以下命令生成密钥，将输出填入 `masterKey`：

```sh
openssl rand -hex 32
```

已有数据库升级时，需将原有 Base64URL 密钥解码为原来的 32 字节后再转成 hex，保持密钥字节不变；不能重新生成密钥，否则无法解密已有数据库。服务端启动只读取配置，不自动生成或写回密钥。

持久化文件均位于 `docker-compose.yaml` 旁，挂载关系如下：

| 宿主机路径 | 容器路径 | 用途 |
| --- | --- | --- |
| `./data/` | `/app/data/` | SQLite 数据，允许服务端读写 |
| `./config/` | `/app/config/` | 主密钥、账号、设备配置与公钥，只读 |

主密钥与 Console 公钥配置统一保存在 `config/server.json`。手工配置时可参考 [config/server.example.json](config/server.example.json)，其 `masterKey` 留空，不能直接用于启动。建议先执行上述 `init` 生成随机密钥，再参照示例填写 Console 公钥。若选择复制模板为 `server.json`，需自行填入安全生成的实际密钥，且不要再运行 `init`。真实 `.env`、`config/server.json` 和公钥文件不纳入版本控制。

先在 iOS「设置 → 服务器与登录 → 本机设备身份」打开「查看与导出公钥」，在 sheet 中查看、复制 PEM 内容或导出 `iphone.public.pem`。无需配置服务器、联网或登录。把这个公钥放入服务器 `config/`，编辑 `config/server.json`：

```json
{
  "username": "owner",
  "masterKey": "保留 init 生成的 64 字符 hex 密钥",
  "agents": [],
  "consoles": [
    { "name": "我的 iPhone", "publicKeyFile": "/app/config/iphone.public.pem" }
  ]
}
```

可配置多台 Console，每台使用独立 P-256 公钥，均具有管理员权限；也可用 `publicKeyPem` 直接填写 PEM 公钥字符串。私钥始终保留在 iPhone。未登记 Console 时，网页会提示手工配置，不能登录。

Console 公钥**每次启动都以配置文件为准**，增删后重启生效，网页不展示管理客户端及其公钥。Agent 公钥首次启动时从配置导入，之后由数据库、Web 管理页和已登录的 iOS Console 即时维护；重启不重新引入已删除的 Agent 公钥。`agents` 初始可为空。

```sh
docker compose config --quiet
docker compose up -d
```

本目录提供 [.env.example](.env.example)，复制为 `.env` 后必须将 `HAKO_PUBLIC_URL` 改为外部客户端实际访问的 HTTPS 根地址，不带路径、查询或 fragment，三端地址需保持一致。Compose 仅将 HTTP 端口暴露到主机 `127.0.0.1:8080`。在主机配置 HTTPS 反向代理，Caddy 示例见 [deploy/Caddyfile.example](deploy/Caddyfile.example)，支持 WebSocket Upgrade。

后台来源校验允许 `Host` 域名大小写差异及显式默认端口（HTTPS 的 `:443`、HTTP 的 `:80`），非默认端口仍必须一致。代理应保留公开域名，不使用 `X-Forwarded-Host` 替代校验。创建二维码等写入请求仍要求 `Origin` 与公开地址完全一致；缺失、`null`、其他来源及跨站请求均拒绝。

编辑配置时保留 `init` 生成的 `masterKey`。容器使用非 root 用户、只读根文件系统、宿主机数据目录挂载、健康检查和自动重启。Windows Docker 或其他 UID 映射环境需要相应设置权限，确保容器 UID 10001 可读写 `data/`、可读 `config/` 中的配置与公钥。

## Web 管理控制台

管理控制台采用 SPA 导航。「接入管理 → 设备管理」展示设备列表、在线状态和能力操作，入口为 `/consilium/agents/overview`。在设备卡片上可以直接打开文件管理或终端。

「接入管理 → 文件管理」位于 `/consilium/agents/files`，通过通用设备命令管理 Kage 用户目录，支持当前目录搜索、显示隐藏项目、新建、重命名、删除、复制路径、文本编辑及 Markdown 预览。保存保留文件编码，遇到版本冲突保留草稿。操作结果不确定时先核对回执或手动检查目录。详见 [Kage 文件管理](../../docs/kage-files.md)。

「接入管理 → 终端」位于 `/consilium/agents/terminal`。选择支持本机终端的在线 Kage，点击「本机 PowerShell」即以 Kage 的 Windows 用户身份在其用户目录启动 Windows PowerShell，无需 SSH 服务或另存密码。具有 Web 管理权限的用户可以执行该 Windows 用户有权执行的命令。也可单独添加 SSH 连接。切换页面或设备时会保留会话和输出，刷新、关闭网页或退出登录会结束会话。关闭本机会话会终止该会话的进程树。

## 通知网关

登录 Sora 管理后台，打开「通知网关」。工作台、通知渠道、消息中心和 Webhooks 使用同一个 Sora 管理会话。通知 API、SQLite 队列和平台投递由 Sora Go 服务处理。Node.js 24 只用于构建前端资源。原生运行前，在 `web/notifications/` 执行 `npm ci && npm run build`。从 `apps/server/` 启动时默认加载 `web/notifications/dist/web`，也可以用 `HAKO_NOTIFICATION_WEB_DIR` 指定产物路径。

- 在「通知渠道」中扫码绑定微信账号，或查看 Apple Push 接收设备。Apple Push 使用已经登记并登录 Hako 的 iPhone，允许系统通知后，Hako 会自动同步设备 Token。网关保留一台接收设备。移除该设备的 Console 公钥并重启后，其推送登记会失效。
- 代码工坊后台任务通知复用此 APNs 设备、凭据和持久化队列，默认关闭；iOS 工坊设置主动开启后才通知任务完成、失败、中断或结果未知。`GET/PUT /api/v1/notifications/workshop` 使用现有 DPoP 登录，返回 `enabled`、`configured`、`registered`；PUT 只接受 `{"enabled":true/false}`。终态只接受已认证的 Windows 工坊连接，不提供公开完成 Webhook。局域网任务也可由配置了云端账号的 Windows 上报，离线不能即时推送。详细语义与限制见 [代码工坊](../../docs/code-workshop.md#后台任务通知)。投递结果在消息中心 Apple Push 历史中显示，来源为「代码工坊」。
- 在「通知渠道 → Apple Push」配置 Apple Team ID、Key ID、Bundle ID（Hako 默认 `me.stackli.hako`）并上传 `.p8` 私钥。后台配置加密保存在通知网关数据库，保存后立即生效。未从后台保存配置时，继续读取 `APNS_TEAM_ID`、`APNS_KEY_ID`、`APNS_BUNDLE_ID` 和 `APNS_KEY_FILE`。设备登记后可在渠道页发送测试通知，也可在「消息中心 → Apple Push」直接发送文本通知，查看直接发送与 Webhooks 的投递结果。
- Go 通知网关使用 Sora 数据目录下的 `notification-gateway/`。首次启动后在后台配置通知渠道并创建 Webhook，调用方使用生成的 Webhook 地址。

Webhook 使用 `POST /webhook/notifications/{token}`。公共信封只有 `channel` 和 `message`；`channel` 选择一个已启用的渠道，同时决定 `message` 的独立格式。向多个渠道发送时分别请求，不混用字段。

Apple Push 使用原生 APNs payload，Apple 定义的字段放在 `message.aps`，应用自定义数据放在 `aps` 外：

```json
{
  "channel": "apns",
  "message": {
    "aps": {
      "alert": { "title": "部署通知", "subtitle": "阅读应用", "body": "部署成功" },
      "sound": "default",
      "badge": 1
    },
    "url": "sample-app://details/example",
    "event": "deployment_completed"
  }
}
```

网关不解释应用自定义数据，不访问其中的链接，也不替换调用方的标题或业务类型。`notificationId` 是唯一保留字段，由网关生成，调用方不得提供。完整发送 payload（含网关生成的标识）不超过 4096 字节。可见通知使用 `apns-push-type=alert`；只有 `content-available:1` 且不含 alert、sound、badge 的后台通知使用 `background` 和优先级 5。推送目的设备、topic、环境和私钥仍由 Sora 管理，不能由消息自定义数据覆盖。

微信文本使用自身结构：

```json
{ "channel": "wechat", "message": { "type": "text", "text": "部署成功" } }
```

微信图片使用 `type=image`，`image.url` 与 `image.base64` 必须且只能提供一个；支持 PNG、JPEG、GIF、WebP，单张不超过 8 MB：

```json
{ "channel": "wechat", "message": { "type": "image", "image": { "url": "https://example.com/report.png" } } }
```

提交返回 202 和 `notificationId`。通过 `GET /webhook/notifications/{token}/{notificationId}` 查询投递状态。`Idempotency-Key` 在 24 小时内重放同一通知；APNs 的完整原生 payload 参与校验，包括标题、声音和所有自定义数据。同一键更换内容或渠道返回 409。反向代理须允许至少 12 MB 的图片请求，并对 Webhook 路径中的 Token 脱敏或跳过访问日志。

此协议从 Sora 0.14.0 起生效。APNs 不再接受旧的 `message.type/text/image` 通用格式或信封顶层 `url`；升级时同步更新 APNs 调用方，微信原有结构不变，不自动迁移或回退。


## Web 管理页

左侧菜单使用 SPA 导航：「设备管理 → 总览」位于 `/consilium/agents/overview`，「应用管理」位于 `/consilium/applications`；`/consilium/` 默认显示设备总览。页面支持直接访问、刷新和浏览器前进/后退，共用管理登录状态，切换页面保留 SSH 会话。

1. 在 Hako iOS「设置 → 服务器与登录」使用本机密钥登录 Console。
2. 浏览器打开 `https://你的服务地址/consilium/`，显示二维码和六位确认码。
3. Hako iOS「设置 → 扫码登录」直接扫描二维码，或在扫码区域下方粘贴并解析网页登录请求。
4. 在确认页核对服务器、来源 IP 及两端确认码，点击「确认登录」，使用设备签名和有效 Console 会话提交批准，无需额外的 Face ID、Touch ID 或设备密码验证。
5. 网页自动完成登录；只扫描不会登录。也可在 Console 拒绝请求。

确认页的「来源 IP」由服务端在浏览器创建二维码时记录，支持 IPv4/IPv6，不是扫码手机的 IP。它是服务端看到的来源地址；经过 NAT、VPN 时通常是出口地址，无法据此取得浏览器设备的局域网 IP。浏览器名称仍用于已登录设备列表，依据 HTTP User-Agent 判断，包含 iOS Chrome 的 `CriOS`、Firefox 的 `FxiOS` 和 Edge 的 `EdgiOS` 标识；该名称只是提示信息。

通过反向代理部署时，在 `.env` 设置 `HAKO_TRUSTED_PROXIES`，填写**服务端实际看到的代理 IP 或 CIDR**，多项以逗号分隔，并重建容器使环境变量生效。原生部署可使用 `127.0.0.1,::1`；Docker 下应填写实际网关/代理地址，不能直接照抄 loopback。默认留空，不信任转发头，显示直接连接地址。仅可信代理提供的 `X-Forwarded-For` 会被读取，并从右向左取首个不可信地址；代理须覆盖或正确追加该头。不要将所有地址设为可信，否则来源可能被伪造。来源 IP 同时用于匿名入口与认证失败限流；它仅通过已认证 Console 的请求详情返回，不写入二维码或公开轮询响应。

限流按身份和用途隔离：Console API 每会话每分钟 600 次（HTTP 与设备 WebSocket 命令共用该会话额度），登录续期每会话每分钟 120 次，Web 管理 API 每浏览器会话每分钟 600 次，工坊 WebSocket 操作每 Console 会话每分钟 600 次。第三方应用凭据校验通过后按应用计数，Agent 连接在签名通过后按设备与通道计数。匿名网页登录、OIDC 发起和 Agent 握手按可信来源 IP 分别限流；认证失败不能扣除其他已认证身份的额度。匿名记录与身份记录分开保存，各自有容量上限和过期清理，容量满时淘汰最早到期的记录，不因此拒绝所有新身份。并发请求、会话数量、消息大小等资源上限继续独立生效。

- Agent：查看在线/离线状态、最近活动时间、密钥指纹；粘贴或读取 PEM 公钥文件登记，查看和下载公钥，移除设备。
- 能力调用：下拉选项完全来自 Agent 上报的能力清单，显示能力名称与版本；用户填写 JSON 对象参数后提交，统一以 JSON 展示返回结果或业务错误。网页不内置具体业务能力、参数模板、字段校验或专用数据展示，也不额外插入清单以外的命令。状态每 10 秒刷新，不自动调用能力。
- 支持 Codex 统计的 Agent 会声明 `query.codex.usage` v1，网页选择该能力并提交 `{}` 即可获取近 7 天用户调用数/token 和处理中会话数、项目名与显示标题；服务端仅透传，不读取本机 Codex 文件或保存历史用量。[统计说明](../../docs/codex-usage.md)。
- 网页 `GET /consilium/api/agents` 返回 `agents,updatedAt`，只展示 Agent，不展示管理客户端列表、数量、公钥或手机登录会话；设备列表接口不返回管理客户端信息。会话查看和网页登录撤销仅接受 iOS Console 的 DPoP 认证，Console 公钥在服务端配置文件中手工维护。
- Agent 修改即时生效，移除后关闭现有连接并拒绝后续认证。Console 从配置移除并重启后，清理其所有会话和未完成的登录挑战；重新加入不会恢复旧会话。

二维码有效期 90 秒，批准和领取只允许一次；二维码不包含浏览器私有 Cookie、Console 凭据或私钥。领取会话必须由原浏览器持有 HttpOnly Cookie 并从正确 origin 发起。刷新二维码废弃同一浏览器之前的请求。只扫描自己正在使用的网页，不批准他人转发的二维码；两端确认码核对参考 [RFC 8628 远程诱导防护](https://www.rfc-editor.org/rfc/rfc8628.html#section-5.4)。

管理页使用 HttpOnly、SameSite=Strict 的独立会话 Cookie，HTTPS 下启用 Secure 和 `__Host-`；修改请求还校验 origin 和 CSRF。网页会话闲置 30 分钟、登录 12 小时、主动退出或服务重启后失效，状态轮询不续期。网页还绑定批准它的 Console 会话：Console 退出、被撤销或重新主动登录替换旧会话后，关联网页会话失效。Console 长期凭据不会传给网页。

iOS「设置 → 服务器与登录 → 已登录设备」统一显示 Console 和有效的网页管理端登录，网页项显示浏览器、登录时间及最近活动时间，可下拉刷新。点击「移除网页登录」可单独撤销所选浏览器会话，该浏览器下次请求即需要重新扫码；其他网页和手机的登录不受影响。此功能需要同步更新服务端和 iOS。网页不提供登录会话列表，手机及网页登录会话统一在 iOS 中管理。

## 第三方应用（iLinker）扫码登录

先用已登录 Hako Console 扫码进入 Web 后台，在「应用管理 → 创建应用」填写应用名称和实际应用地址（HTTPS 或局域网 HTTP）。服务端自动生成应用 ID 和随机 32 字节 SK，并展示可直接粘贴到 iLinker 的配置：

```dotenv
HAKO_URL=https://hako.example.com
HAKO_CLIENT_ID=<生成的应用 ID>
HAKO_CLIENT_SECRET=<生成的 SK>
```

SK 仅在创建 / 轮换响应中出现一次；列表和数据库不保存原始 SK。无需编辑 `server.json` 或手工计算哈希。应用、启用状态和 SK 的 SHA-256 哈希保存到现有加密数据库，重启保留；备份时保留数据库及原 `masterKey`。

在 iLinker 配置上述环境变量并重启，首次用本地密码进入「系统设置 → Hako 扫码登录」绑定。需同时更新手机端以显示第三方应用和绑定用途；旧版手机拒绝 v2 二维码。Sora 自身管理后台仍使用 v1 二维码，不受影响。

应用管理支持停用 / 启用和轮换 SK。停用或轮换即时撤销该应用的待登录请求和授权会话；重新启用不恢复旧授权。轮换后在 iLinker 更新 SK 并重启；丢失 SK 时也通过轮换恢复。SK 不应发送到聊天、写入仓库或出现在二维码中。应用管理接口受原有管理 Cookie、来源校验和 CSRF 保护；应用 SK 本身不能创建应用或生成其他 SK。

应用 API 位于 `/api/v1/app-login/*`，使用 `Authorization: Bearer <原始密钥>` 和 `X-Hako-Client`，只可操作本应用的请求和授权；手机批准仍需 DPoP。90 秒请求只可兑换一次，兑换私有凭据不进入二维码或浏览器。手机「已登录设备」可查看和移除应用会话。完整接口、稳定账号标识、过期与撤销规则见 [认证协议](../../docs/server-authentication.md#第三方应用扫码登录)。Sora 重启使现有应用会话失效，但持久化账号标识和 iLinker 绑定保持不变。应用凭证不可进入 Sora 管理后台。

## 应用级接口与命名

认证使用 `/api/v1/auth/*`，会话管理使用 `/api/v1/sessions` 与 `/api/v1/web-sessions/{id}`，设备业务使用 `/api/v1/agents/*`，名称已按职责划分，继续沿用。Console 是管理客户端角色，不限定为设备监控。

扫码请求详情、批准和拒绝统一使用 `/api/v1/auth/web-login/requests/{id}` 及其 `/approve`、`/deny` 子路径，二维码使用 `hako://web-login?v=1&server=<origin>&request=<id>`。原 `/api/v1/admin-login/requests/*` 和 `hako://admin-login` 不再支持，服务端与 iOS 必须同步更新，更新后刷新网页二维码。`/consilium/` 和 `/consilium/api/*` 表示 Web 管理控制台及其 Cookie/CSRF 接口，继续沿用。完整约定见 [Hako 服务器认证协议](../../docs/server-authentication.md)。

网页 Agent 列表统一使用 `GET /consilium/api/agents`，原 `/admin/api/overview` 已移除。账号信息仍由 `/consilium/api/session` 返回。Console 会话可查看，但不再提供 `DELETE /api/v1/sessions/{id}`；本机退出使用 `/api/v1/auth/logout`。要禁止某台 Console 再次登录，应移除配置文件中的公钥并重启服务。

## 设备调用接口

- Console：`POST /api/v1/agents/{id}/requests`，使用 DPoP 会话认证。
- Console 登记 Agent：`POST /api/v1/agents`，使用同样的 DPoP 会话与设备签名认证，正文为 `{"name":"我的设备","publicKeyPem":"PEM 公钥"}`；服务端自动生成 5 位设备 ID（大写字母和数字，以字母开头），成功返回 HTTP 201 及 `id,keyId`，无需重启。iOS 和网页只需填写名称与公钥。接口仍接受可选的 `id`，格式为 `[A-Z][A-Z0-9]{0,4}`。与网页共用 RSA 公钥校验、重复检查及持久化；重复公钥或显式指定的 ID 返回 409，非法设备信息、公钥或私钥返回 400。需要同步更新服务端与 iOS。
- 网页：`POST /consilium/api/agents/{id}/requests`，使用管理 Cookie 与 CSRF。
- 正文：`{"method":"query.all","version":1,"params":{}}`。
- HTTP 200 返回 `{"result":任意JSON值}` 或 `{"error":{"code":"错误码","message":"错误信息"}}`；转发及鉴权失败使用 HTTP 错误状态。
- Agent 使用 WebSocket v4，在 `hello.capabilities` 中声明动作名与版本；Console 和网页的设备列表接口返回最近一次成功认证的 `capabilities`（离线仍保留，首次连接前为 null）。服务端原样保存能力清单，不校验或解释命令名称、类别、版本、参数、结果与新增字段，也不按清单拦截调用。新增设备命令无需修改服务端。

超时、断线可能发生在动作已经执行之后，有副作用的动作应先确认结果再决定是否重试。具体格式及限制见[设备监控协议](../../docs/device-monitoring.md)。

## 登记设备

1. Windows → 服务器设置 → 生成密钥或导入 RSA 私钥 → 导出公钥，在已登录 iOS 的「设备监控 → 添加 Agent」填写设备名称，粘贴或导入 RSA 公钥；也可使用 Web 管理页「登记 Agent」，设备 ID 均由服务端自动生成。设置 Windows 服务地址和账号，保存并连接；认证失败后完成登记需重新连接。
2. iOS → 设置 → 服务器与登录 → 查看与导出公钥 → 复制内容或导出文件，手工配置到服务端 `consoles` 后重启；此操作不要求填写服务器信息或登录。
3. iOS → 设置 → 服务器与登录 → 在 sheet 填写 HTTPS 地址和账号 → 点击右上角勾号保存 → 再打开「服务器与登录」使用本机密钥登录，即可监控和批准网页登录。
4. iOS 选择在线设备，按设备声明的能力查询数据或发起操作；支持系统指标的设备可查看 CPU、物理内存和本次采样时间。

iOS 设备 ID 为公钥的 RFC 7638 JWK 指纹，无需另行配置。服务端从已登记公钥计算相同 ID，校验请求签名和会话绑定。

## 登录态与撤销

- 访问令牌 15 分钟有效，刷新凭据无固定或闲置到期时间；只有在未撤销、密钥匹配时才能续期。
- 刷新凭据轮换，保留上一轮的请求 ID，用于恢复丢失的响应；不同请求 ID 重用旧凭据会撤销整个会话。
- 每个业务请求都校验设备签名、时间、请求 JTI、访问令牌哈希及服务端会话。JTI 防重放记录持久保存。
- 同一设备重新主动登录会替换该设备旧会话。关闭 App 或重启服务端不等于退出。
- iOS 支持本机退出及单独撤销网页登录，不提供远程删除其他 Console 会话。离线退出立即停止本地使用，密封保存仅用于撤销的凭据，恢复网络后重试。
- 在配置文件删除 Console 公钥并重启，相关会话被清理；重新加入不会复活旧会话。

操作员需要撤销所有 Console 登录时，先停止服务，再操作数据库，避免运行中的内存状态覆盖撤销结果：

```sh
docker compose stop server
docker compose run --rm server revoke-consoles
docker compose up -d server
```

这不会删除已登记公钥，用户仍可主动用合法设备重新登录。设备遗失时应同时移除对应公钥。

## 本地开发与验证

需要 Go 1.26 或更新版本：

```sh
go test ./...
go vet ./...
go run ./cmd/sora-server init
go run ./cmd/sora-server
```

独立 Linux x64 二进制统一输出到仓库根目录 `dist/server/sora-server-linux-amd64`：Windows 执行 `./scripts/publish.ps1`，Linux/macOS 执行 `bash scripts/publish.sh`。CI 同时提供该产物；Docker 部署继续使用本目录的 Dockerfile 和 Compose 配置。

默认配置文件 `config/server.json`、数据目录 `data/`；可通过 `HAKO_CONFIG_FILE`、`HAKO_DATA_DIR` 覆盖。主密钥在配置文件的 `masterKey` 字段中维护。`HAKO_LISTEN` 默认 `:8080`。本地开发默认公开地址 `http://localhost:8080`；仅 loopback 允许 HTTP。iOS 始终要求 HTTPS。

测试覆盖 Console 和 Agent 认证、签名重放、长期会话、轮换恢复、退出、查询转发、离线和超时，以及二维码过期、拒绝、刷新、浏览器绑定、一次性领取、确认码与签名 nonce、Console 撤销联动、Cookie/CSRF、并发 Agent 登记及配置迁移。网页和二维码生成功能内嵌于二进制，无需 CDN 或前端运行依赖。

iOS 扫码、相机权限、会话列表和网页登录移除需在 iPhone 上验收；涉及 iOS 改动时沿用本机已配置工作台异步构建、签名和打包，在线授权设备可用时安装启动；macOS CI 继续执行其协议检查与打包。

Windows 真实联调可将 `HAKO_WINDOWS_CHECKS` 设置为 [Windows 检查程序](../windows/README.md) 的绝对路径后运行 `go test ./internal/server -run TestWindowsAgentEndToEnd -v`。该检查启动真实 C# 代理，验证 RSA 认证、请求转发及实际 CPU/内存采样。

协议见 [设备监控协议](../../docs/device-monitoring.md)。返回 [仓库说明](../../README.md)。

设备命令使用 `query.` / `action.` / `admin.` 前缀，前两类在主进程执行，管理命令在守护进程执行，详见 [命名规范](../../docs/agent-command-naming.md) 与 [v4 协议](../../docs/device-monitoring.md)。查询支持 `query.all` 聚合及 `query.system.metrics` 单项；操作 `action.network.http.check` v1 接收 `{ "url": "https://example.com/" }`，由 Agent 检测连通性。所有调用均包含独立 `version`。

局域网 iLinker 可登记 `http://192.168.0.2:8001`（含端口）。HTTP 应用地址支持私有 IPv4、IPv6 ULA、回环、链路本地地址、localhost / .localhost 和 .local 主机；公网应用仍使用 HTTPS，地址不带路径、查询或片段。手机端需同步更新地址校验。该地址仅用于手机确认展示，Hako 不请求该地址；应用 SK 和手机认证仍发送到 HTTPS Hako 服务。

## 通用 OIDC 登录

Hako 内原生子应用还可使用独立的[原生应用授权码与 PKCE 协议](../../docs/server-authentication.md#原生子应用自动鉴权)：首次明确同意，之后复用有效 Console 授权自动登录。应用 Secret 和 Hako 应用授权仅保留在第三方后端，业务 API 继续直连其独立 HTTPS 地址；不改动网页扫码和 OIDC 的确认流程。

Hako iOS 首页通知按钮展示当前全部待处理登录请求，涵盖管理网页登录、第三方扫码及 OIDC。点击条目才打开确认 Sheet，输入原浏览器六位码并明确批准；前台静默刷新，不自动弹窗。通知接口不返回确认码，原有浏览器／客户端领取绑定保留；需同步更新 iOS 和服务端。接口与边界见 [登录请求通知](../../docs/server-oidc.md#手机登录请求通知)。

服务端提供 Discovery、Authorization Code Flow、PKCE S256、独立 RS256 ID Token/JWKS，以及隔离的 OIDC UserInfo 访问令牌。第三方应用必须显式开启 OIDC，登记精确 HTTPS 回调、允许 scope 和 Secret 认证方式；普通扫码应用不会自动变成 OIDC 客户端。单账号稳定 subject 不受用户名或 Console 换钥影响，无邮箱时不返回邮箱字段。

应用管理页支持创建/配置 OIDC、复制通用接入信息、轮换 Secret 和停用。手机通过 v3 请求明确批准，支持桌面二维码和同机打开确认页；领取仍绑定原浏览器 Cookie。授权、Token 与第三方本地会话的撤销边界不同，无完整单点注销。

完整部署、API、生命周期、签名密钥备份与验证范围见[通用 OIDC 说明](../../docs/server-oidc.md)；首个客户端示例见 [Headplane v0.8.2 接入](../../docs/clients/headplane-oidc.md)。iOS 须同步更新；当前实现没有取得 OpenID 完整认证，自动化协议测试也不代表真实实例或 SSH 验收。


### iOS 原生第三方应用管理

Hako iOS「设置 → Hako 服务 → 第三方应用」支持登记、列表、启停、扫码／原生授权／OIDC 三个独立开关和 Secret 轮换，与 Web 管理端共用记录。原生接口 `GET/POST /api/v1/applications`、`PATCH /api/v1/applications/{id}`、`POST /api/v1/applications/{id}/rotate` 使用可信 Console 会话和 DPoP；不接受管理 Cookie 或第三方应用凭据。写请求要求 JSON，每 Console 会话每分钟最多 30 次。需同步更新 iOS 和服务端，现有 Web 管理接口及自定义扫码接口保持兼容。

### 应用登录方式开关

服务端 0.8.20 在应用登记中提供 `qrEnabled`、`nativeEnabled` 和 `oidc.enabled` 三个独立开关，`enabled` 仍为总开关。三种登录方式默认关闭；已有记录缺少扫码或原生开关时也为关闭，升级后需在网页或 iOS「配置登录方式」中按用途明确开启。已有 OIDC 配置保留。保存登录方式会撤销该应用的旧请求和 Hako 授权，重新开启不恢复旧授权。管理后台自己的 Console 扫码不受影响。Cerno 原生接入只需开启原生授权，不要求同时开启扫码或 OIDC。

## Web 与原生客户端共用连接备份

原生 Console 使用 DPoP 访问 `GET/PUT /api/v1/connection-backups/{kind}/{scope}`，Web 管理登录使用现有 `GET/PUT /consilium/api/connection-backups/{kind}/{scope}`。两条鉴权入口调用同一处理函数，读取、覆盖同一个账号和设备范围的 `ConnectionBackups` 记录，不建立另一套同步存储。格式、密码加密、覆盖和导入语义保持一致；原生客户端不能用浏览器 Cookie 冒充 Web 登录。

Hako iOS 和 Sora Web 使用同一份密码加密备份、Argon2id 参数、AES-GCM 信封及终端 version 1 数据格式。原生客户端打包本地 worker 和 hash-wasm，密码只用于本次本地加解密；通过共享资源校验防止实现分叉。终端备份可保存 PowerShell、SSH 密码或设备私钥路径，并保留账号密码元数据；不包含私钥文件内容。

已认证的原生 Console 终端和 Web 管理终端具有相同的本机 Shell 权限。服务端仅转发授权与终端帧，PowerShell 请求、参数及生命周期由 Agent 校验处理。
