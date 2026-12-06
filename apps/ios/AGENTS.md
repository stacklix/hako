# iOS 协作规范

## 测试脚本与 CI

- Swift 回归测试和类型检查的编译参数、源文件清单及执行命令统一放在 `scripts/test-swift.sh`；`.github/workflows/ios.yml` 按组调用脚本，不重复维护这些命令。FRP 测试继续使用 `scripts/test-frp.sh`，Python 测试使用 `unittest discover`。
- 新测试优先加入已有业务分组；新增分组时同时更新脚本的 `groups` 清单、执行分支和工作流调用，确保默认 `all` 与 CI 覆盖相同的 Swift 测试分组。用 `bash scripts/test-swift.sh --list` 查看分组，用 `bash scripts/test-swift.sh <分组>` 运行，省略参数运行全部 Swift 分组。
- 新增、移动或删除源文件时，同步更新受影响测试的显式依赖清单，保留原有编译选项、测试夹具和执行参数；不得通过删减测试或忽略失败来完成迁移。测试产物写入脚本创建的临时目录，退出时清理，不写回源码目录。
- 修改测试脚本或工作流后运行 `bash -n scripts/test-swift.sh`、受影响分组及 `python3 -m unittest discover -s Tests -p 'test_*.py'`。路径检查须覆盖脚本内的 Swift 源文件，工作流检查须保证分组没有遗漏；本地与 CI 使用同一入口。

## 重要操作按钮

- 表单内容区的重要提交、确认、创建、保存和流程完成操作统一使用 `HakoActionButtonStyle()`，外观以组网管理「生成密钥」按钮为准。占满可用宽度、最小高度 44pt、10pt 圆角、15pt 水平内边距、subheadline medium 字重。Sheet 顶部操作遵循下方的工具栏规范。
- 保存、确认等主操作使用高对比度的实心按钮。浅色模式为深底浅字，深色模式为浅底深字。普通次要按钮使用中性配色，深色模式为深灰底 `#262629` 和浅色文字。按下及禁用时降低透明度。重要操作统一采用上述按钮尺寸和圆角。
- 取消构建任务等其他危险操作保留 `.destructive` 语义。使用全宽按钮时，采用 `HakoActionButtonStyle(destructive: true)`。浅色模式使用浅红底、深红字；深色模式使用暗红底 `#331D22`、浅红字 `#FF9DA8` 和暗红描边 `#62323B`。危险配色优先于主次配色。
- 表单内容区的取消与确认同时出现时，在同一行等宽排列，取消在左、确认在右，间距 12pt。返回或关闭用 `HakoActionButtonStyle(primary: false)`，右侧确认按实际动作选择主样式或危险样式。
- 普通导航栏图标、菜单项和列表入口继续使用原生样式；本规范针对重要操作按钮。新建或修改相关页面时遵守，不要求无关页面整体重做。

## 子应用设置入口

- 子应用页面的设置按钮统一参考「容器管理」，使用 SF Symbols `slider.horizontal.3`（滑杆图标）。
- 使用原生工具栏图标按钮，放在导航栏右上角：`ToolbarItem(placement: .topBarTrailing)`；同类入口保持系统默认的尺寸、颜色和按钮样式。
- 设置按钮必须提供描述具体用途的 `accessibilityLabel`，例如「Arcane 连接设置」「服务器与登录设置」。
- 新增或调整同类设置入口时沿用此规范，不单独改用齿轮等其他图标。

## 弹出页面

- 需要弹出的页面默认通过 `.sheet` 呈现并复用 `SettingsSheet`，包括从设置按钮打开的配置页。用户明确指定其他展示方式时按其要求执行。
- Sheet 标题居中。左上角使用 `xmark` 关闭，有保存或确认操作时在右上角使用 `checkmark`。按钮使用原生工具栏样式，并为图标提供描述实际操作的 `accessibilityLabel`。
- 表单内容区用于字段和说明。通过 `saveEnabled` 控制保存可用状态，并通过 `hasChanges` 在关闭或下滑时保护未保存的修改。

## 表单字段名称

- 所有表单字段必须始终显示字段名称（key），包括空值、已填写、编辑中及禁用状态；不能仅用输入框占位文字说明字段用途。
- 文本、密码和多行输入优先采用上下布局：上方为字段名称，下方为输入控件，使用 `VStack(alignment: .leading, spacing: 6)`；名称使用 `.font(.subheadline).foregroundStyle(.secondary)`。名称可由明确的独立分组标题提供，多字段分组仍须逐项标注。
- 占位文字仅用于输入提示或示例，填写后字段名称仍须保留。字段内容和名称应支持大字号及换行。
- 密码、API Key、Token 等敏感值继续使用 `SecureField` 遮蔽内容，字段名称照常显示；“显示 key”指显示字段名称。
- 输入控件保留明确的 `accessibilityLabel`，与可见字段名称含义一致。新增或修改表单时检查所有字段是否符合此规范。

## 列表分隔线

- Form / List 分组内的行分隔线必须完整对齐整行内容区两端，不能从右侧状态文字、标签或图标处开始。
- 自定义行（尤其是包含 HStack、Spacer、Label、配置状态的 NavigationLink）须在整行视图上显式设置 `.alignmentGuide(.listRowSeparatorLeading) { _ in 0 }` 和 `.alignmentGuide(.listRowSeparatorTrailing) { $0.width }`，并占满可用宽度；不要只给内部文字设置。
- 普通自定义行优先使用共享 `.hakoFormRow()`，居中内容可指定 `.hakoFormRow(alignment: .center)`。说明、加载、错误和按钮行同样适用；修饰器放在整行最外层，不能只放进 Button 的 label 或 ButtonStyle 内部。
- 同一分组统一行内边距。已采用零行内边距、内容自行 padding 的通栏分隔线行继续保持通栏。
- 带原生排序把手的行使用共享 `hakoReorderRow(showsSeparator:)`，在整行背景上绘制分隔线；内容 alignment guide 不包含系统把手。组内最后一行不画底线，后面还有普通行时保留底线。
