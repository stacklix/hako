import SwiftUI

enum CompassApplicationModule {
    static let page = HakoPinnedPage(applicationID: HakoApplications.Application.compass.rawValue,
        route: "main", key: "main", title: "指南针", subtitle: "", symbol: "location.north.circle")

    static let module = HakoApplicationModule(
        application: .compass, category: .life, subtitle: "查看方向、经纬度与海拔", icon: .asset("CompassIcon"),
        destination: { AnyView(CompassView()) }, register: { registration in
            registration.pins.append { registry in
                registry.register(applicationID: page.applicationID, route: page.route) { _ in AnyView(CompassView()) }
            }
        })
}
