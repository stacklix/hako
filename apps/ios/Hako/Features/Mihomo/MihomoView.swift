import SwiftUI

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
