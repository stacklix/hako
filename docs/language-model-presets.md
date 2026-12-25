# 大模型预设与协议

大模型设置提供 OpenAI、Claude、Gemini、DeepSeek、Kimi 开放平台、Kimi Code、MiniMax 的官方接口预设。选择服务商、模型、速度和推理强度后填写 Token 即可保存；配置名称可选，自定义接口仍可手动填写格式、地址和模型 ID。Kimi 开放平台、Kimi Code 和 MiniMax 可选择中国大陆或国际接口。切换凭据接收域名时清空原 Token，Token 保存在系统钥匙串，并可通过 iCloud 钥匙串同步。

主应用选定默认模型与服务配置。AI 笔记本、投资记账、金融数据和日志助手分别可以沿用默认模型，或从主应用当前接口返回的列表中选择其他模型；子应用没有服务商、接口地址或 Token 的编辑入口。每个子应用的模型选择独立保存，不修改主应用默认值或其他子应用。主应用切换服务配置或更改接口后，子应用沿用新配置的默认模型，不把旧接口的模型 ID 用于新接口。主应用仅更改同一服务配置的默认模型时，子应用的独立选择继续保留。

主应用编辑表单的「服务商配置」分组只包含服务商、可用的服务区域和 Token；「模型配置」分组包含模型、速度、推理强度、上下文窗口和生图选项。自定义接口的名称、API 格式和地址也在模型配置中填写。可点击的模型名称使用正常文字颜色，空值提示使用次要文字颜色。

上下文窗口默认读取模型列表中的 `context_length`（例如 Kimi Code）或 `max_input_tokens`（Claude），保留接口返回的精确 token 数，不把输出限制 `max_tokens` 当作上下文容量。接口未提供有效容量时明确显示未知，并由具体功能使用自身默认预算；也可手动指定本地预算。手动设置优先于自动容量，不会改变模型和账号的真实上限。

容量元数据随配置保存；切换地址、协议或 Token 时清除，成功刷新列表后按本次结果更新。切换模型或 Kimi 快速档时匹配实际请求的模型 ID，子应用独立选型同样使用对应容量。主应用仅展示通用说明，具体的上下文整理策略由使用该配置的功能决定。

连接测试期间锁定配置编辑、删除、保存和重复测试，页面仍可上下滚动并逐项查看已完成的测试结果。开始测试时收起 Token 输入键盘。

笔记本可在同一接口下独立选择生图模型、沿用主应用设置或关闭生图。分享扩展的交易识别使用投资记账当前生效的模型。每轮请求固定使用开始时解析出的配置；模型变化后的新请求沿用各助手已有的上下文隔离规则。

Kimi 开放平台使用按量付费的开放平台 Token；Kimi Code 使用 Code 控制台创建的 Token 和会员额度，两者互不通用。Kimi Code 默认选择 K3.1 Pro，提供标准、快速档和低、高、最高推理强度；快速档及模型权限由会员方案决定。国内及国际请求都发送至所选区域的 Code 接口，切换到开放平台时不会沿用 Code Token。Kimi Code 按官方面向编程场景的会员规则使用，客户端保持自身身份标识。

速度与推理选项按模型能力展示，不将各家的参数视为通用参数。没有独立加速档的模型显示标准速度；模型自动控制推理时不发送强度参数。快速档可能额外收费，可用模型和权限由账号决定。DeepSeek V4 Pro 不支持图片，连接测试将图片标记为“不支持”，发送图片前也会提示切换模型。

选择服务商后，上方「模型」可直接打开接口返回的模型列表，支持搜索、手动填写及选择内置模型，不需要切换到自定义接口。切换同一服务商的模型时保留接口区域、Token 和协议，保存后再次编辑仍识别为原服务商。已知模型使用内置的速度、推理及能力规则，其他模型使用服务商默认参数，避免继承不支持的设置。

服务商配置下不重复展示「对话模型」。选择自定义接口后，显示「对话模型」以选择或手动填写实际模型 ID；上下文窗口和支持的生图模型仍可单独设置。

## 协议与续接

- OpenAI 预设使用 Responses API，支持文本、图片和函数调用。流式响应确认 `response.completed` 后才交付可执行的工具调用；后续请求保留完整输出项、加密推理项和 `call_id`，使用 `store: false`，不依赖服务端保存会话。
- Claude 使用 Messages API，推理强度写入 `output_config.effort`，支持的模型可选择 `speed: fast`。
- Gemini、DeepSeek、Kimi 开放平台、Kimi Code、MiniMax 使用各自的 OpenAI 兼容 Chat Completions 接口。Gemini 工具调用保留 `extra_content` 中的思考签名；工具续接保留服务商返回的思考内容。
- Kimi K3.1 Pro 快速档使用对应的 highspeed 模型 ID；MiniMax M3 使用准入层级选择速度，M3.1 Flash 不发送该参数。MiniMax M3 的思考开关与 Flash 的推理强度分别映射，不发送不支持的组合。
- HTTP 错误读取有界的服务商错误说明并在本机展示，隐藏凭据；请求日志不写错误响应正文、消息内容或 Token。

各助手共用上述接口和流式解码，并按各子应用的选择解析本轮生效模型。切换模型、速度或推理强度后开启新对话，避免混用不同模型的上下文。

## 官方能力来源

预设按 2026-11-17 核对的官方文档维护；更新模型时同步更新参数回归测试。

| 服务商 | 模型与参数文档 |
| --- | --- |
| OpenAI | [模型](https://developers.openai.com/api/docs/models)、[函数调用](https://developers.openai.com/api/docs/guides/function-calling)、[快速](https://developers.openai.com/api/docs/guides/fast-mode)、[极速](https://developers.openai.com/api/docs/guides/ultrafast-mode) |
| Claude | [模型](https://platform.claude.com/docs/en/models/overview)、[推理强度](https://platform.claude.com/docs/en/build-with-claude/effort)、[快速模式](https://platform.claude.com/docs/en/build-with-claude/fast-mode) |
| Gemini | [模型](https://aistudio.google.com/docs/models)、[OpenAI 接口](https://aistudio.google.com/docs/openai) |
| DeepSeek | [模型与能力](https://api-docs.deepseek.com/quick_start/pricing/)、[思考模式](https://api-docs.deepseek.com/guides/thinking_mode/) |
| Kimi | [模型](https://platform.kimi.ai/docs/models)、[推理强度](https://platform.kimi.ai/docs/guide/use-reasoning-effort) |
| Kimi Code | [独立接口与认证](https://www.kimi.com/code/docs/en/)、[模型和参数](https://www.kimi.com/code/docs/en/kimi-code/models.html)，按 2026-12-18 文档核对 |
| MiniMax | [国际接口](https://platform.minimax.io/docs/api-reference/text-openai-api)、[中国大陆接口](https://platform.minimax.cn/docs/api-reference/text-openai-api) |

`Tests/LanguageModelPresetAssertions.swift` 与现有记账助手测试共同覆盖参数组合、凭据隔离、Responses 流式完成、加密推理续接、工具调用 ID、Gemini 签名和错误脱敏。iOS CI 同时运行记账助手与数据助手的协议检查。
