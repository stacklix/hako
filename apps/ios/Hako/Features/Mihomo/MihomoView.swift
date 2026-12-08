import SwiftUI

extension View {
    func mihomoRestartConfirmation(store: MihomoStore, isPresented: Binding<Bool>, tab: MihomoTab) -> some View {
        alert("重启内核", isPresented: isPresented) {
            Button("取消", role: .cancel) { }
            Button("重启内核", role: .destructive) {
                guard !store.busy else { return }
                Task { _ = await store.perform(.kernel("restart"), tab: tab) }
            }.disabled(store.busy)
        } message: {
            Text("此操作影响远端内核，代理连接可能中断。")
        }
    }
}

struct MihomoActionSheet: View {
    @ObservedObject var store: MihomoStore
    let action: MihomoAction
    let tab: MihomoTab
    @Environment(\.dismiss) private var dismiss
    @State private var attempted = false
    var body: some View {
        SettingsSheet(title: action.title, isBusy: store.busy) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    Text(action.warning).foregroundStyle(.secondary)
                    if let error = store.operationError, attempted { MihomoNotice(text: error, error: true) }
                    HStack(spacing: 12) {
                        Button("取消") { dismiss() }.buttonStyle(HakoActionButtonStyle(primary: false))
                        Button(store.busy ? "正在执行…" : action.title) {
                            attempted = true
                            Task { if await store.perform(action, tab: tab) { dismiss() } }
                        }.buttonStyle(HakoActionButtonStyle(destructive: true)).disabled(store.busy || attempted)
                    }
                    if attempted && !store.busy { Text("结果未确认时请关闭此页并刷新，核对后再发起新的操作。").font(.footnote).foregroundStyle(.secondary) }
                }.padding(24)
            }
        }
    }
}
