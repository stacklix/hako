# 网页连接加密备份

此功能仅用于 Sora 网页工坊连接和网页 SSH 终端连接，iOS 不参与。

## 操作语义

工坊设置的「连接与电脑」页和终端左侧连接列表提供「保存配置到后台」「从后台拉取」。每次操作都使用共享应用内密码弹窗，密码输入整行可聚焦。保存要求两次输入一致；拉取只输入一次。取消、切换页面、切换设备、退出登录不会导入尚未完成的备份。

保存导出当前范围的完整配置，用本次输入的密码加密后无条件覆盖后台记录。不下载原备份、不验证原密码、不要求版本号、不处理冲突；最后成功写入的请求生效。网络结果不确定时不自动重试。

拉取下载后在浏览器完整解密、解析、校验，再按稳定连接 `id` 合并：相同 ID 的完整记录（含凭据）直接覆盖，新增 ID 加入，本地独有记录保留。不会弹出冲突选择或自动启动连接。云端默认连接在合并后有效时作为默认项；空备份不清除本地连接。终端保持每台设备最多 32 个连接，工坊导入最多 128 个；合并超限拒绝整次导入。

备份包含连接 ID、名称、默认连接和对应连接字段。工坊包含地址、App ID 和 Token；终端包含主机、端口、用户名、认证方式、已记住的密码、记住标记和已信任的主机指纹。未记住的临时 SSH 密码不备份；会话、输出、命令和未保存的编辑内容不备份。备份时间在保存或拉取结果中显示。

## 加密封装

浏览器在一次性 Web Worker 中使用 Argon2id v1.3，从原样 UTF-8 密码派生 32 字节密钥：内存 65536 KiB、迭代 3 次、并行度 4，16 字节随机 salt。随后使用 AES-256-GCM，12 字节随机 nonce、128 位认证标签。每次保存重新生成 salt 和 nonce。明文 JSON 最大 1 MiB。

Argon2 实现随静态资源本地分发，使用固定版本 hash-wasm 4.12.0 的 `dist/argon2.umd.min.js`，保留对应许可证；无需运行时访问第三方服务。依赖可由 `npm pack hash-wasm@4.12.0 --ignore-scripts` 获取。主页面仅允许同源 Worker，只有加密 Worker 的 CSP 增加 `wasm-unsafe-eval`，不允许任意 JavaScript eval。

上传体为以下封装，二进制字段使用标准、带填充的 Base64：

```json
{
  "formatVersion": 1,
  "owner": "<当前登录账号>",
  "kind": "workshop",
  "scope": "all",
  "kdf": "argon2id",
  "kdfParams": { "memoryKiB": 65536, "iterations": 3, "parallelism": 4 },
  "salt": "<16 字节随机盐>",
  "cipher": "AES-256-GCM",
  "nonce": "<12 字节随机 nonce>",
  "ciphertext": "<密文及末尾 16 字节认证标签>"
}
```

GCM 附加认证数据是以下数组的 UTF-8 JSON 编码，顺序固定：

```text
["hako.connection-backup", formatVersion, owner, kind, scope,
 kdf, memoryKiB, iterations, parallelism, salt, cipher, nonce]
```

明文结构为 `{version:1, connections:[...], defaultID:<连接 ID 或 null>}`。算法、参数、封装版本、账号和设备范围必须匹配，防止替换密文或恶意增加 KDF 资源消耗。密码、派生密钥不上传、不持久化、不写日志；操作后清空输入，终止 Worker，尽可能清零临时字节数组。密码遗失无法由后台找回；仍有本地配置时可用新密码重新保存。

## 后台持久化与接口

复用现有 SQLite 主库的加密 `state.value` 文档，在其中增加 `connectionBackups` 映射。映射键为后端生成的 `[config.Username, kind, scope]` JSON，值为 `{envelope, createdAt, updatedAt}`。无需新增明文连接表或改变现有数据库版本。主库服务端密钥解密后，连接内容仍然是用户密码加密的密文。

| 范围 | GET / PUT 路径 |
| --- | --- |
| 当前账号的全部工坊连接 | `/consilium/api/connection-backups/workshop/all` |
| 当前账号、指定 Kage 的终端连接 | `/consilium/api/connection-backups/terminal/{agentID}` |

这些接口仅接受原管理网页登录会话，第三方应用会话和原生 Console 接口不开放备份访问。写入沿用同源、JSON Content-Type、CSRF 和会话限流；终端要求设备仍在登记列表，离线设备可备份或拉取。所有权取自后端账号配置，不接受客户端另指定账号。后台只校验封装和大小，不知道密码是否正确，也不能验证密文内的连接。

GET 返回完整记录；不存在返回 `404 connection_backup_not_found`。PUT 原子替换对应记录，保留创建时间、更新后端生成的更新时间，仅返回两个时间。请求体上限 1500000 字节，密文上限 1 MiB 加 16 字节认证标签；不接收明文密码或其他未知字段。响应禁止缓存。不同类型和设备记录互不覆盖。

本功能保护后台备份。导入后本地配置继续使用现有 localStorage，实际连接认证使用现有链路；备份加密密码与 SSH 密码、App Token 分开。

## 验证

`node --test tests/*.test.cjs` 覆盖真实 Argon2/AES-GCM 加解密、随机化、密码错误、篡改、参数限制、覆盖合并、设备隔离、临时密码排除和无效备份不写入。`go vet ./...` 与 `go test -race ./...` 覆盖鉴权、CSRF、同源限制、封装、覆盖、隔离和持久化。

`node tests/run-connection-backup-browser.cjs` 使用 Playwright Core 和独立无头 Chrome，在带实际 CSP 的页面验证真实 Worker、密码弹窗、整行聚焦、覆盖旧密码、导入、不自动连接和切换页面取消。浏览器和模块路径由验证环境提供。
