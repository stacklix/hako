import SwiftUI

enum RouterApplicationModule {
    static let module = HakoApplicationModule(
        application: .router, category: .management, subtitle: "TP-LINK · 接入设备 · IP/MAC 绑定", icon: .asset("RouterIcon"),
        routeApplications: [.init(id: "router", title: "路由器")],
        destination: { AnyView(RouterView()) })
}
