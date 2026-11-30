# Caddy 反向代理配置

容器详情的「反向代理」仅用于当前 Arcane 连接及 Agent 下，Compose 服务名为 `caddy` 的项目。项目根目录的 `Caddyfile` 必须包含独占行 `# hako:caddy version=1`。

## 配置归属

Caddyfile 是唯一来源。Hako 将 `version → sites → rules → match/upstream → fallback` 结构序列化到管理区域内的 `# hako:config` 注释，并在同一区域生成全局 INFO 日志、用户指定的 `access_log` snippet 及站点规则。不额外维护 JSON 配置文件。

新配置可从以下空管理区域开始；因区域中包含全局日志配置，须放在所有手写站点之前。已有手写规则不会自动导入：

```caddyfile
# hako:caddy version=1
# hako:managed-begin
# hako:managed-end
```

管理区域必须唯一、完整，且与其中的结构化元数据一致。版本不支持、标记重复、生成内容被手动修改或区域外存在冲突的全局配置 / `access_log` snippet 时停止编辑，不覆盖文件。区域外手写内容和原有换行字节保持原样。元数据包含规则的 Header 值，Base64 不是加密；应按敏感配置保护 Caddyfile 和备份。

## 规则与日志

各入口独立保存有序规则，通过 `route` 内的有序 `handle` 实现第一条命中后转发。路径与全部 Header 条件同时满足。目录前缀 `/foo` 匹配 `/foo` 和 `/foo/*`，不匹配 `/foobar`；Header 名称不区分大小写，值为精确匹配。可选择移除路径前缀和匹配用请求 Header。未匹配请求固定返回 `401 Unauthorized`。

每条启用规则和每个入口的默认 401 使用独立日志名，包含稳定的入口 ID 与规则 ID。日志位于 `/data/logs`，权限 `0644`，轮转 `20mb`、保留 `5` 份及 `168h`。所有入口的匹配 Header（包括停用规则）忽略大小写去重后，从每一个访问日志中删除；同时删除请求的 `Authorization`、`Proxy-Authorization`、`Cookie`、用户模板的 `X-App-Token`，以及响应 `resp_headers` 下的 `Set-Cookie`。

预览默认仅展示管理区域，可切换全部配置；预览与变更差异展示 Header 真实值。结构化元数据默认折叠显示为可读 JSON。编辑表单保留 Header 值显示 / 隐藏开关。API 读取只记录元信息，终端应用输出不保存到 Hako 日志；上述查看行为不关闭访问日志的强制过滤。

## 应用

需将该项目根目录 Caddyfile 可写挂载到容器 `/etc/caddy/Caddyfile`（或将整个项目目录挂载到 `/etc/caddy`），并提供可写持久化 `/data`。其他路径或无法可靠确认来源的挂载不执行写入。

Hako 核对当前容器、项目、文件内容及权限后，通过当前 Arcane Agent 的容器终端在 Caddy 容器内执行单次事务：取得 `/data/.hako-caddy-apply.lock`、准备私有候选文件、核对原文件、`caddy validate`、再次检查外部修改、备份、写入并核对内容、`caddy reload`。候选文件置于原配置同目录以保持相对 import 的解析位置，该目录也需可写。通过原路径写入以支持单文件 bind mount。备份位于 `/data/hako-caddy-backups/<操作ID>.Caddyfile`，目录权限 `0700`、备份权限 `0600`。

校验失败或文件冲突不会写入。写入失败、reload 失败或连接中断时准确区分已知阶段与结果不确定状态，不自动重试；草稿保留。用户应核对磁盘配置、备份和 Caddy 实际运行状态后继续。锁用于阻止 Hako 的并发应用，外部编辑器仍需避免在应用期间修改文件。
