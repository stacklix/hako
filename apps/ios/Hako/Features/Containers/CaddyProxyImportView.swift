import SwiftUI

struct CaddyProxyImportSheet: View {
    @ObservedObject var store: ArcaneStore
    @ObservedObject var data: CaddyProxyData
    let agent: String
    let details: ArcaneContainerDetails
    @State private var acknowledged = false
    @State private var confirming = false
    @State private var difference = true

    var body: some View {
        SettingsSheet(title: "导入现有 Caddyfile", hasChanges: data.pendingImport, isBusy: data.applying) {
            Form {
                Section("目标") {
                    LabeledContent("Agent", value: store.environments.first(where: { $0.id == agent })?.displayName ?? agent).arcaneRowSeparators()
                    LabeledContent("项目", value: details.project ?? "未知").arcaneRowSeparators()
                    Text("项目根目录 / Caddyfile").font(.caption).foregroundStyle(.secondary).arcaneRowSeparators()
                }
                if data.loading { Section { ProgressView("正在读取并识别现有配置…") } }
                if let error = data.error { Section { Text(error).font(.footnote).foregroundStyle(.orange).arcaneRowSeparators() } }
                if let plan = data.importPlan {
                    Section("识别结果") {
                        LabeledContent("监听入口", value: "\(plan.configuration.sites.count)").arcaneRowSeparators()
                        LabeledContent("转发规则", value: "\(plan.ruleCount)").arcaneRowSeparators()
                        ForEach(plan.configuration.sites) { site in
                            VStack(alignment: .leading, spacing: 4) { Text(site.listen).font(.body.monospaced()); Text("\(site.rules.count) 条规则").font(.caption).foregroundStyle(.secondary) }.arcaneRowSeparators()
                        }
                    }
                    if !plan.retained.isEmpty {
                        Section("未导入 · 原样保留") { ForEach(plan.retained, id: \.self) { Text($0).font(.footnote).arcaneRowSeparators() } }
                    }
                    Section("需要核对的变化") { ForEach(plan.notices, id: \.self) { Text($0).font(.footnote).arcaneRowSeparators() } }
                    Section {
                        Toggle("显示完整变更差异", isOn: $difference).arcaneRowSeparators()
                        Text(preview(plan)).font(.system(.caption, design: .monospaced)).textSelection(.enabled).arcaneRowSeparators()
                    } header: { Text(difference ? "完整 Caddyfile 差异" : "生成后的完整 Caddyfile") } footer: {
                        Text("这里直接显示 Header 真实值，仅用于核对；不会记录到 Hako 应用日志。结构化元数据默认折叠。")
                    }
                    Section {
                        DisclosureGroup("结构化元数据") {
                            Text(metadata(plan)).font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                        }.arcaneRowSeparators()
                    }
                    Section {
                        Toggle("我已核对完整差异及未导入内容", isOn: $acknowledged).arcaneRowSeparators()
                        Button { confirming = true } label: {
                            if data.applying { ProgressView().frame(maxWidth: .infinity) }
                            else { Text("校验、备份并应用导入").frame(maxWidth: .infinity) }
                        }.buttonStyle(HakoActionButtonStyle())
                            .disabled(!acknowledged || !data.editable || store.fileSaveBlockReason != nil).arcaneRowSeparators()
                    }
                }
                if let message = data.message { Section { Text(message).font(.footnote).textSelection(.enabled).arcaneRowSeparators() } }
                if data.uncertain {
                    Section {
                        Button("重新读取并识别（丢弃草稿）") { Task { await load() } }.arcaneRowSeparators()
                    } footer: { Text("请先核对 Caddy 运行状态。重新读取仅核对文件，不会自动再次应用。") }
                }
                if !data.loading && data.importPlan == nil && !data.applying && data.message == nil {
                    Section { Button("重新读取并识别") { Task { await load() } }.arcaneRowSeparators() }
                }
            }
            .task { if data.importPlan == nil && !data.uncertain { await load() } }
            .alert("应用导入后的配置？", isPresented: $confirming) {
                Button("校验并应用") { Task { await data.apply(store: store, agent: agent, details: details) } }
                Button("取消", role: .cancel) { }
            } message: { Text("确认后才会检查文件冲突，在 Caddy 容器内校验、备份、写入并重载。失败时不会自动重试。") }
        }
    }

    private func load() async {
        acknowledged = false
        guard let client = try? store.client() else { return }
        await data.load(client: client, agent: agent, details: details, discard: true, importExisting: true)
    }

    private func preview(_ plan: CaddyImportPlan) -> String {
        do {
            let next = try plan.document.preview(plan.configuration, scope: .full)
            return difference ? CaddyProxyDiff.text(old: plan.document.source, new: next) : next
        } catch { return (error as? CaddyProxyError)?.message ?? "无法生成导入预览。" }
    }
    private func metadata(_ plan: CaddyImportPlan) -> String {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(plan.configuration)).map { String(decoding: $0, as: UTF8.self) } ?? "无法生成元数据。"
    }
}
