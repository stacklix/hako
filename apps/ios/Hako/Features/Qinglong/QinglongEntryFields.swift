import SwiftUI

// Used by manual entry and assistant draft editing; neither view submits a request.
struct QinglongTaskFields: View {
    @Binding var fields: [String: String]
    @Binding var enabled: Bool
    var timingNotice = "按青龙面板时区执行，修改在保存后生效。"
    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("任务信息")
                VStack(spacing: 0) {
                    field("任务名称", key: "name")
                    separator
                    field("执行命令", key: "command", multiline: true)
                }.qinglongCard(padding: 0, cornerRadius: 16)
            }
            VStack(alignment: .leading, spacing: 10) {
                sectionTitle("执行计划")
                VStack(spacing: 0) {
                    field("Cron 表达式", key: "schedule")
                    separator
                    Toggle(isOn: $enabled) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("自动执行").font(.subheadline)
                            Text("关闭后仍可手动运行").font(.caption).foregroundStyle(QinglongStyle.muted)
                        }
                    }.toggleStyle(.switch).tint(.green).padding(16)
                }.qinglongCard(padding: 0, cornerRadius: 16)
                Text(timingNotice).font(.caption).foregroundStyle(QinglongStyle.muted).padding(.horizontal, 3)
            }
        }
    }
    private var separator: some View { Rectangle().fill(QinglongStyle.line).frame(height: 1).padding(.horizontal, 16) }
    private func sectionTitle(_ title: String) -> some View { Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(QinglongStyle.muted).padding(.horizontal, 3) }
    private func field(_ title: String, key: String, multiline: Bool = false) -> some View {
        let binding = Binding(get: { fields[key] ?? "" }, set: { fields[key] = $0 })
        return VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline).foregroundStyle(.secondary)
            if multiline {
            TextField("", text: binding, axis: .vertical).lineLimit(3...12)
                .font(.system(.footnote, design: .monospaced)).frame(minHeight: 72, alignment: .topLeading)
                .accessibilityLabel(title)
            } else {
            TextField("", text: binding).font(key == "schedule" ? .system(.body, design: .monospaced) : .body)
                .accessibilityLabel(title)
            }
        }.textInputAutocapitalization(.never).autocorrectionDisabled().padding(16)
    }
}

struct QinglongRecordFields: View {
    let resource: QinglongResource
    @Binding var fields: [String: String]
    @Binding var enabled: Bool
    let showsSchedule: Bool
    var errorMessage: String? = nil
    var body: some View {
        Section {
            field(resource == .envs ? "变量名" : "订阅名称", "name")
            if resource == .envs { field("变量值", "value"); field("备注", "remarks") }
            if resource == .subscriptions {
            if fields["type"] == QinglongSubscription.privateRepository {
                LabeledContent("订阅类型", value: "私有仓库")
            } else {
                Picker("订阅类型", selection: Binding(get: { fields["type"] ?? QinglongSubscription.repository }, set: { fields["type"] = $0 })) {
                    Text("仓库").tag(QinglongSubscription.repository)
                    Text("单文件").tag(QinglongSubscription.file)
                }.accessibilityLabel("订阅类型")
            }
            field(fields["type"] == QinglongSubscription.file ? "文件地址（Raw）" : "仓库地址", "url")
            if fields["type"] == QinglongSubscription.file {
                Text("填写可直接下载脚本内容的 HTTP 或 HTTPS 地址。GitHub 文件请使用 Raw 地址。单文件名称由青龙生成；需要按子目录组织脚本时，可使用仓库订阅。")
                    .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
            } else {
                Text("脚本放入青龙按仓库和分支生成的子目录，可用包含关键词筛选需要的脚本。")
                    .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
            }
            field("别名", "alias")
            Text("用于标识订阅和归类拉取日志，不决定脚本保存位置。")
                .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
            if showsSchedule {
                field("拉取计划（Cron）", "schedule")
                Text("此计划只控制脚本更新频率，脚本执行时间在“任务”中设置。")
                    .font(.footnote).foregroundStyle(.secondary).hakoFormRow()
            }
            if fields["type"] != QinglongSubscription.file {
                DisclosureGroup("更多选项") { field("分支", "branch"); field("包含关键词", "whitelist"); field("排除关键词", "blacklist") }
            }
            }
        } footer: {
            if let errorMessage {
                Text(errorMessage).font(.footnote).foregroundStyle(.orange).textCase(nil)
            }
        }
        if resource == .envs { Section { Toggle("启用此变量", isOn: $enabled).font(.subheadline) } }
    }
    private func field(_ title: String, _ key: String) -> some View {
        let wholeRowFocus = resource == .envs || resource == .subscriptions
        return QinglongTextField(title, text: Binding(get: { fields[key] ?? "" }, set: { fields[key] = $0 }), wholeRowFocus: wholeRowFocus)
            .listRowInsets(wholeRowFocus ? EdgeInsets() : nil)
            .alignmentGuide(.listRowSeparatorLeading) { _ in resource == .subscriptions ? 20 : 0 }
            .alignmentGuide(.listRowSeparatorTrailing) { resource == .subscriptions ? $0.width - 20 : $0.width }
    }
}
