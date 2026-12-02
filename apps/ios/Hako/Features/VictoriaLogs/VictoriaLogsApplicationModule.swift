import SwiftUI

enum VictoriaLogsApplicationModule {
    static let module = HakoApplicationModule(application: .victoriaLogs, category: .management,
        subtitle: "VictoriaLogs · 检索 · 实时日志", icon: .asset("VictoriaLogsIcon"),
        routeApplications: [.init(id: "victoria-logs", title: "日志")], destination: { AnyView(VictoriaLogsView()) })
}
