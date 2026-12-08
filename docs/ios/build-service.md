# iOS 构建与更新服务协议

Hako 的「构建与更新」中心使用通用 HTTP 协议。服务显示名称、公网地址及可选局域网地址由用户配置，客户端不识别具体服务实现。公网地址须为 HTTPS，且不包含凭据、查询参数或片段；地址可包含部署路径前缀。

首次使用时服务名称和地址均为空，不请求构建服务，也不登记其通知订阅；GitHub 来源仍独立查询。可清空全部服务字段以移除连接。未配置服务不影响其他应用的添加与管理。

Hako 为内置应用，应用标识为 `hako`，Bundle ID 为 `me.stackli.hako`。其他 iOS 应用由用户填写名称、Bundle ID、服务应用标识和可选 GitHub 仓库、分支、工作流。配置及排序纳入现有 iCloud 偏好同步，构建缓存不参与同步。

其他应用可从系统相册选择图标，保存后用于概览、详情和管理列表。图标在本机居中裁为方形并生成小尺寸缩略图（最多 4 KB），随应用配置同步；可更换或移除。原始照片不发送给构建服务。

## 发布版本

`GET <服务地址>/<应用标识>/latest.json` 返回：

```json
{
  "version": "1.2.3",
  "build": "2185.24.19",
  "builtAt": "2026-12-04T05:00:00Z",
  "manifest": "manifest-0123456789abcdef.plist",
  "summary": "本次变更摘要"
}
```

`summary`、`manifest` 可省略。没有 manifest 时仅提供下载页，不提供 OTA 安装。manifest 文件名限定为 `manifest-<16 位小写十六进制>.plist`，相对于发布页地址解析。系统安装始终使用公网 HTTPS 地址。版本和构建号按数值分段比较；只对当前 Hako 安装版本判断是否可更新，不读取其他应用的安装状态。

GitHub 来源可填写独立发布页地址，并使用同一 `latest.json` 约定。构建记录通过 GitHub Actions API 按用户配置的仓库、分支和工作流读取；阶段使用实际 job 名称，详情固定到具体运行及 attempt。

## 构建快照

`GET <服务地址>/<应用标识>/build-status.json` 返回该应用的活动任务和最近 10 条已结束任务；必须先按应用过滤，再限制历史数量。

```json
{
  "appId": "reader",
  "bundleId": "me.example.reader",
  "updatedAt": "2026-12-04T05:00:00Z",
  "stale": false,
  "active": [],
  "history": [{
    "id": "0123456789abcdef0123456789abcdef",
    "target": "Reader",
    "createdAt": "2026-12-04T04:00:00Z",
    "finishedAt": "2026-12-04T04:03:55Z",
    "build": "2185.24.19",
    "summary": "改进阅读体验",
    "state": "succeeded",
    "elapsedSeconds": 235,
    "stages": {"prepare": "succeeded", "build": "succeeded", "publish": "succeeded"},
    "stageDurations": {"prepare": 12, "build": 205, "publish": 18}
  }]
}
```

快照中的 `appId` 必须与请求应用一致。`hostUsage` 可选，含 `cpuPercent`、`memoryPercent`。任务的 `project`、`build`、`summary`、`currentStage`、`failedStage`、`replacedBy`、`cancellationRequested`、`elapsedSeconds`、`stageDurations` 可省略；工程只返回适合公开展示的名称。

任务状态为 `queued`、`running`、`stalled`、`succeeded`、`failed`、`cancelled`、`interrupted`。阶段状态为 `pending`、`running`、`succeeded`、`failed`、`cancelled`、`skipped`。客户端支持准备、预检、编译、签名、打包、安装、启动和发布阶段，额外阶段按接口原名展示。

`stale=true` 或快照超过 90 秒未更新时，客户端保留上次状态与更新时间，并每隔 2 秒重新读取，单轮最多读取 3 次，让服务后台刷新缓存后自动显示最新进度；仍过期时继续提示进度暂未更新，不把过期数据当作最新结果。首次请求失败不能返回虚构的空队列。客户端仅在中心、应用详情或任务详情可见且处于前台时轮询，活动构建每 5 秒检查，其余每 30 秒检查；请求失败保留最近成功结果。

已结束任务可返回 `finishedAt`，使用任务实际结束时间；活动任务为空或省略。概览中的“已完成”状态下显示最近一次成功构建的结束时间，缺少该字段时只显示状态，不用创建时间或快照更新时间推算。GitHub Actions 使用对应 run attempt 下全部 Job 的 `completed_at` 最大值，并按 run ID 与 attempt 缓存。

## 提交本机构建

“构建服务”中可配置一个完整的构建触发地址，默认留空，所有应用共用。该地址独立于查询服务根地址，客户端直接请求填写的地址，不拼接应用路径，也不自动改用另一个地址重试。未配置时仍可查看历史；发起构建时会提示先配置。GitHub Actions 保持只读。

用户只需在应用详情中填写本次变更摘要，然后确认提交。摘要去除首尾空白后不能为空，最多 300 个 UTF-16 代码单元。请求如下：

```http
POST <构建触发完整地址>
Content-Type: application/json
Authorization: Bearer <独立构建服务 Token>
Idempotency-Key: <本次提交的 UUID>

{"bundleId":"me.example.reader","summary":"改进阅读体验"}
```

Bundle ID 从当前应用配置自动读取；客户端不发送工程路径、签名材料、设备或命令行参数。服务端负责校验 Token，根据预先登记的 Bundle ID 查找应用的工程与构建配置，再提交后台任务。Hako 仅保存和携带构建服务提供的独立 Token，不识别服务实现，也不使用 GitHub 凭据。Token 单独存放在安全存储中，绑定到完整触发地址，不写入应用配置，不发送到查询接口。切换触发地址时重新读取对应凭据，不自动沿用旧服务的 Token。

服务端校验并持久保存请求后立即返回 HTTP 202，不等待构建号、源码扫描、快照复制或编译。同一请求的已确认结果也可返回 HTTP 200。响应包含应用身份以及与构建快照相同格式的受理任务：

```json
{
  "bundleId": "me.example.reader",
  "task": {
    "id": "0123456789abcdef0123456789abcdef",
    "submissionId": "01234567-89ab-cdef-0123-456789abcdef",
    "target": "Reader",
    "createdAt": "2026-12-05T03:00:00Z",
    "summary": "改进阅读体验",
    "state": "queued",
    "stages": {"prepare": "pending"}
  }
}
```

客户端核对 Bundle ID、摘要和受理标识后显示“已受理”，关闭提交表单，并自动通过当前应用的构建快照跟踪进度。`submissionId` 是本次请求的 UUID，在受理、准备和实际构建之间保持不变；实际构建任务生成后，`id` 可变为构建任务标识。详情页通过 `submissionId` 继续跟踪同一次构建，不因任务 ID 变化而停留在旧的准备状态。受理不表示构建成功。

服务端将待执行请求持久保存，后台依次检查活动构建、准备环境与源码，再调用构建工具。受理和准备中的请求也必须出现在现有构建快照中，`state=queued` 表示已受理，`state=running,currentStage=prepare` 表示准备中。准备失败进入历史记录，并通过 `statusDetail` 给出不含凭据或本机路径的失败原因。服务重启后继续执行尚未开始的请求；已经开始但结果无法确认的提交标记为中断，不自动重放。客户端在有活动任务时每 5 秒自动更新进度，离开页面后停止轮询。

提交中防止重复确认。结果不确定时保留摘要和请求标识，由用户刷新记录后决定重试；相同内容的重试使用相同标识。

服务端须持久化去重：相同标识和内容返回同一请求的当前任务，相同标识但不同内容返回 409；若上次执行结果不确定，不再执行第二次。认证失败返回 401/403，应用未登记返回 404，应用已有待处理请求返回 409，繁忙返回 429，服务不可用或提交结果未确认返回 503。后台发现应用已有活动构建时，不重复创建构建，将该请求记为失败并在快照中解释原因。错误响应可使用 `{"error":"错误代码","message":"安全的错误说明"}`，不返回私有工程路径或凭据。连接测试只查询状态和发布信息，不通过提交真实构建来测试。

## 通知

Hako 的推送设备登记使用 `POST <服务地址>/hako/push/subscription`，JSON 为 `{"id":"<32 位小写十六进制设备登记标识>","token":"<APNs token>"}`。`token=null` 表示撤销该登记。接收者固定为 Hako，通知内容可以来自服务管理的任意已登记 iOS 应用；无需在 Hako 中添加应用才接收通知。

结果推送使用 `type=build_result`，附带 `appId`、`appName`、`bundleId`、`taskId`、`result`、`published` 及标准 APNs `aps`。客户端仅向已配置服务读取该应用的构建快照，以应用标识、Bundle ID 和同一任务 ID 核实任务归属，不用 URL 判断服务身份。通知中的 `sourceURL` 不参与解析、去重或跳转，不请求通知携带的地址，也不自动修改配置。未关注应用可临时查看并手动添加。配置连接变化后会重新处理尚未成功打开的通知。 首次列表没有匹配任务时，客户端最多等待两次刷新；未更新的时间戳、过期快照或刷新失败只表示暂时无法确认，不推断任务不存在或来自其他服务。只有确认收到本次检查之后生成、且时间戳向前推进的有效快照，才提示最近记录未包含该任务。已核实的任务直接传给详情页，不再用页面旧缓存重复判定。提示中的「重新检查」以及刷新操作可以重试未完成的通知定位。

服务负责成功、失败、取消和中断通知及去重。成功构建等待发布流程结束，区分已发布、仅构建完成及发布失败；无须发布页也可发送失败结果。GitHub 在此功能中仅用于查询，不由客户端发送构建通知。服务升级前已结束的历史构建不补发。
