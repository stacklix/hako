import SwiftUI

enum MihomoApplicationModule {
    static let module = HakoApplicationModule(application: .mihomo, category: .management,
        subtitle: "概览 · 流量统计 · 线路 · 配置", icon: .asset("MihomoIcon"),
        destination: { AnyView(MihomoView()) })
}
