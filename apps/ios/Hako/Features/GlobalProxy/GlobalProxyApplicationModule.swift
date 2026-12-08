import SwiftUI

enum GlobalProxyApplicationModule {
    static let module = HakoApplicationModule(application: .globalProxy, category: .development,
        subtitle: "多协议代理工具", icon: .asset("GlobalProxyIcon"), destination: { AnyView(GlobalProxyView()) })
}
