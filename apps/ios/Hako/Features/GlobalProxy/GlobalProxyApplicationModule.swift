import SwiftUI

enum GlobalProxyApplicationModule {
    static let module = HakoApplicationModule(application: .globalProxy, category: .development,
        subtitle: "SOCKS5 · 全局连接 · 流量统计", icon: .asset("GlobalProxyIcon"), destination: { AnyView(GlobalProxyView()) })
}
