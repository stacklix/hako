import SwiftUI

enum MihomoApplicationModule {
    static let module = HakoApplicationModule(application: .mihomo, category: .management,
        subtitle: "概览 · 流量统计 · 线路 · 配置", icon: .asset("MihomoIcon"),
        routeApplications: [.init(id: "mihomo-core", title: "Mihomo · 内核 API"), .init(id: "mihomo-control", title: "Mihomo · 配置管理 API")],
        destination: { AnyView(MihomoView()) })
}
