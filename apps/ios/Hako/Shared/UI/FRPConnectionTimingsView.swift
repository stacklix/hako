import SwiftUI

struct FRPConnectionTimingsView: View {
    @State private var samples: [FRPConnectionTimingSample] = []
    var body: some View {
        SettingsSheet(title: "FRP 分阶段明细") {
            List {
                Section {
                    Text("最近 \(samples.count) 条连接或预建立操作，最多保留 \(FRPConnectionTimingStore.capacity) 条。")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("刷新明细") { Task { await reload() } }
                        .buttonStyle(HakoActionButtonStyle(primary: false))
                } footer: {
                    Text("只记录数值与阶段状态，不记录地址或凭据。预建立只完成 STCP / SOCKS5 鉴权，不提前连接目标；目标 HTTPS 仍由 iOS 验证。每条连接可能对应多条 HTTP 请求，不能把连接明细与接口样本强行一一对应。")
                }
                if samples.isEmpty {
                    Section { Text("暂无 FRP 分阶段记录。请将路由器公网代理切换为 FRP / SOCKS5，发起请求后刷新；Sora 请求不会产生这些记录。") }
                }
                ForEach(samples, id: \.id) { sample in
                    Section {
                        Text(sample.detail).font(.footnote.monospaced()).textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } header: {
                        Text("\(sample.time.formatted(date: .omitted, time: .standard)) · \(sample.purpose)")
                    }
                }
            }
        }
        .task { await reload() }
    }
    private func reload() async { samples = await FRPConnectionTimingStore.shared.snapshot() }
}
