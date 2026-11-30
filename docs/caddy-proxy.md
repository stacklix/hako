# Caddy 反向代理配置

容器详情的「反向代理」仅用于当前 Arcane 连接及 Agent 下，Compose 服务名为 `caddy` 的项目。项目根目录的 `Caddyfile` 必须包含独占行 `# hako:caddy version=1`。

## 导入存量配置

入口为「容器详情 → 操作 → Caddy 配置 → 导入现有 Caddyfile」，未添加 Hako 标记的项目也可进入。读取、识别及预览不会写文件。支持单个裸 `reverse_proxy`、`route` 内按顺序的 `handle`、简单 `handle_path`、字面路径、X-Service 与 X-App-Token 精确条件，以及显式 HTTP/HTTPS 单上游。多入口地址拆成独立监听入口。

每个站点完整识别后才转换；不支持的处理指令、正则、复杂上游等使整个站点留在管理区外，按原始字节保留，并列出原因。未使用 `route` 的多条匹配 handle 因 Caddy 自动排序无法保证一致，不自动转换。`/foo/*` 导入目录前缀后会额外匹配 `/foo`，识别页明确提示，必须人工核对完整差异。

全局只接受既定 INFO 日志，`access_log` 仅接受已约定模板及默认敏感字段删除配置；其他全局设置、自定义日志模板、顶层外部 import、非空 Hako 管理区域或不完整标记不会被覆盖。识别结果包括入口、规则、保留块及行为变化，用户确认完整差异后再校验、备份、写入并重载。Token 真实值仅出现在核对界面，不写应用日志。文件识别标记沿用 version=1；内部结构化配置单独校验 map 格式。旧版有序规则及其元数据不自动转换或覆盖，由用户手动更新。自定义 map、expression、未知匹配 Header 等仍须完整识别，不能识别时保留整个站点并说明原因。

## 结构化配置来源

Caddyfile 是唯一来源。Hako 将 `version → sites → rules → match/upstream → fallback` 结构序列化到管理区域内的 `# hako:config` 注释，并在同一区域生成全局 INFO 日志、用户指定的 `access_log` snippet 及站点规则。不额外维护 JSON 配置文件。

新配置可从以下空管理区域开始；因区域中包含全局日志配置，须放在所有手写站点之前。已有手写规则不会自动导入：

```caddyfile
# hako:caddy version=1
# hako:managed-begin
# hako:managed-end
```

管理区域必须唯一、完整，且与其中的结构化元数据一致。版本不支持、标记重复、生成内容被手动修改或区域外存在冲突的全局配置 / `access_log` snippet 时停止编辑，不覆盖文件。区域外手写内容和原有换行字节保持原样。元数据包含规则的 Header 值，Base64 不是加密；应按敏感配置保护 Caddyfile 和备份。

## 规则与日志

各入口分为 Service 规则和路径规则。生成两张 `map`：路径表输出后端、Service、认证及所需处理参数；Service 表优先精确选择，只有 Header 为空时引用路径表。参数使用请求内的简短名称，不同监听入口的请求相互独立。只有实际需要时才生成路径改写、协议选择或 Header 处理列。每个监听入口统一一份访问日志，文件名包含稳定入口 ID，避免跨入口冲突。

X-Service 值按字面精确匹配，不限制请求路径；未知、停用的 Service 直接 401，不回退到公开路径。只有 X-Service 为空时才按路径规则顺序选择第一条匹配，再验证 Token；认证失败不继续尝试后续规则。目录前缀 `/foo` 匹配 `/foo` 和 `/foo/*`，不匹配 `/foobar`。路径规则支持保留完整路径或移除匹配前缀；精确路径移除后转发为 `/`。根路径和所有路径不允许移除前缀。Service 值和同类型路径条件不可重复，包含停用规则。

每条规则独立选择公开访问或 Token 认证，认证 Header 固定为 X-App-Token。Token 直接保存在 Caddyfile 的表格与结构化元数据中，不使用环境变量；启用认证时空 Token、控制字符及占位符被拒绝。Service 值仅接受字母、数字、下划线和短横线。`route` 中先设置默认拒绝日志并完成认证，随后冻结选中的参数，统一处理路径和 Header，再共用反向代理。每个入口只有一个 HTTP 代理；同时存在 HTTPS 上游时另有一个共用 TLS 代理，不为每个服务生成代理块。所有服务及默认 401 使用同一个日志选择，不生成逐规则日志匹配器或 rule 列。可选择通过 `header_up` 删除转发请求中的 X-Service / X-App-Token，原始 X-Service 仍允许出现在访问日志中。

每个入口的全部服务与默认 401 统一写入 `hako_s<入口ID>_access.log`，通过 service 和 X-Service 字段区分。日志位于 `/data/logs`，权限 `0644`，轮转 `20mb`、保留 `5` 份及 `168h`。全部访问日志强制删除请求的 X-App-Token、Authorization、Proxy-Authorization、Cookie，以及响应的 `resp_headers>Set-Cookie`。X-Service 允许记录，并以 `log_append <service` 在认证和请求改写之前记录所选规则名称，认证失败也能记录命中的服务。转发前删除路由 Header 时，通过早期 `log_append <X-Service` 保留客户端原始 Service 值。

预览默认仅展示管理区域，可切换全部配置；预览与变更差异展示 Token 真实值。结构化元数据默认折叠显示为可读 JSON。Token 编辑默认隐藏，可切换显示。API 读取只记录元信息，终端应用输出不保存到 Hako 日志。内置“测试匹配”仅在草稿中模拟选择、认证及路径改写，不发请求、不记录测试 Token。

## 应用

需将该项目根目录 Caddyfile 可写挂载到容器 `/etc/caddy/Caddyfile`（或将整个项目目录挂载到 `/etc/caddy`），并提供可写持久化 `/data`。其他路径或无法可靠确认来源的挂载不执行写入。

Hako 核对当前容器、项目、文件内容及权限后，通过当前 Arcane Agent 的容器终端在 Caddy 容器内执行单次事务：取得 `/data/.hako-caddy-apply.lock`、准备私有候选文件、核对原文件、`caddy validate`、再次检查外部修改、备份、写入并核对内容、`caddy reload`。候选文件置于原配置同目录以保持相对 import 的解析位置，该目录也需可写。通过原路径写入以支持单文件 bind mount。备份位于 `/data/hako-caddy-backups/<操作ID>.Caddyfile`，目录权限 `0700`、备份权限 `0600`。

校验失败或文件冲突不会写入。写入失败、reload 失败或连接中断时准确区分已知阶段与结果不确定状态，不自动重试；草稿保留。用户应核对磁盘配置、备份和 Caddy 实际运行状态后继续。锁用于阻止 Hako 的并发应用，外部编辑器仍需避免在应用期间修改文件。
