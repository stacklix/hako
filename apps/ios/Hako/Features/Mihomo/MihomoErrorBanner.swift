import SwiftUI

struct MihomoErrorBanner: View {
    @ObservedObject var store: MihomoStore
    let tab: MihomoTab
    private var issues: [MihomoReadIssue] { MihomoReadIssue.visible(store.errors, tab: tab) }
    var body: some View {
        if !issues.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                MihomoNotice(text: issues.count == 1 ? issues[0].message : "部分数据读取失败（\(issues.count) 类问题），请查看详情。", error: true)
                DisclosureGroup("查看受影响的功能") {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(issues) { issue in
                            VStack(alignment: .leading, spacing: 4) {
                                if issues.count > 1 { Text(issue.message) }
                                Text(issue.resources.map(MihomoReadIssue.title).joined(separator: "、"))
                            }
                        }
                        if issues.flatMap(\.resources).contains(where: { store.updated[$0] != nil }) {
                            Text("已保留上次成功读取的数据。")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                }.font(.caption).foregroundStyle(.secondary)
            }.mihomoCard()
        }
    }
}
