import SwiftUI

enum VictoriaLogsApplicationModule {
    static let module = HakoApplicationModule(application: .victoriaLogs, category: .management,
        subtitle: "VictoriaLogs · 检索 · 分析 · 实时日志", icon: .asset("VictoriaLogsIcon"),
        destination: { AnyView(VictoriaLogsView()) })
}
