import SwiftUI

struct RouterRequestTimingsView: View {
    @State private var samples: [RouterRequestSample] = []
    @State private var loading = false
    @State private var confirmingClear = false
    @State private var showingFRPTimings = false
    @State private var hasFRPTimings = false
    private var groups: [RouterRequestGroup] { RouterRequestGroup.grouped(samples) }
    var body: some View {
        SettingsSheet(title: "请求耗时对比") {
            List {
                Section {
                    Text("按具体接口归类，同一接口分别统计 FRP / SOCKS5、Sora 和局域网直连。切换代理后执行相同操作，再刷新本页比较。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Text("最近 \(samples.count) 次请求 · 最多保留 \(RouterRequestTimingStore.capacity) 次")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button(loading ? "正在刷新…" : "刷新统计") { Task { await reload() } }
                        .buttonStyle(HakoActionButtonStyle(primary: false)).disabled(loading)
                } footer: {
                    Text("平均值包含失败及取消；有响应次数不代表登录或业务操作成功。计时从单次 HTTP 调用到完整响应或失败，包含 Sora 转发过程，不含首次 FRP 建连。历史仅存在本机缓存；原始日志另行保留。FRP 分阶段明细见“设置 → 工具 → 日志”的“FRP 分阶段耗时”，可用系统指标中的本机客户端端口关联。")
                }
                Section {
                    Button { showingFRPTimings = true } label: {
                        Label("FRP 分阶段明细", systemImage: "stopwatch")
                    }
                } footer: {
                    Text("查看预建立命中、目标 CONNECT、目标首字节及等待预建立完成的耗时；连接级明细不等于单接口统计。")
                }
                if groups.isEmpty {
                    Section { Text("暂无请求记录，请先访问路由器。").foregroundStyle(.secondary) }
                }
                ForEach(groups) { group in
                    Section {
                        ForEach([RouterRoute.frp, .sora, .direct], id: \.rawValue) { route in
                            if let summary = group.summary(for: route) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(route.title).font(.subheadline.weight(.medium))
                                    Text("平均 \(ms(summary.average)) · 最近 \(ms(summary.latest))")
                                        .font(.subheadline).monospacedDigit()
                                    Text("\(summary.count) 次 · 有 HTTP 响应 \(summary.responses) 次 · 最小 \(ms(summary.minimum)) · 最大 \(ms(summary.maximum))")
                                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                            }
                        }
                        DisclosureGroup("最近请求（最多 10 次）") {
                            ForEach(group.samples.prefix(10)) { sample in
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("\(sample.route.title) · \(ms(sample.milliseconds))").monospacedDigit()
                                    Text("\(sample.time.formatted(date: .omitted, time: .standard)) · \(sample.outcome) · HTTP \(sample.httpStatus.map(String.init) ?? "无响应")")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                                .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                        .alignmentGuide(.listRowSeparatorTrailing) { $0.width }
                    } header: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(group.interface.title)
                            Text(group.interface.id).font(.caption).textCase(nil)
                        }
                    }
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("清空", systemImage: "trash", role: .destructive) { confirmingClear = true }
                        .disabled(loading || (samples.isEmpty && !hasFRPTimings))
                        .accessibilityLabel("清空耗时对比统计")
                }
            }
        }
        .sheet(isPresented: $showingFRPTimings) { FRPConnectionTimingsView() }
        .task { await reload() }
        .alert("清空耗时对比记录？", isPresented: $confirmingClear) {
            Button("取消", role: .cancel) { }
            Button("清空", role: .destructive) {
                Task { await clear() }
            }
        } message: { Text("仅清空本机耗时对比及 FRP 分阶段缓存，不删除原始日志，也不修改路由器配置。") }
    }
    private func clear() async {
        guard !loading else { return }
        loading = true; defer { loading = false }
        await RouterRequestTimingStore.shared.clear()
        await FRPConnectionTimingStore.shared.clear()
        samples = await RouterRequestTimingStore.shared.snapshot()
        hasFRPTimings = !(await FRPConnectionTimingStore.shared.snapshot()).isEmpty
    }
    private func ms(_ value: Double) -> String { String(format: "%.1f ms", value) }
    private func reload() async {
        guard !loading else { return }
        loading = true; defer { loading = false }
        samples = await RouterRequestTimingStore.shared.snapshot()
        hasFRPTimings = !(await FRPConnectionTimingStore.shared.snapshot()).isEmpty
    }
}
