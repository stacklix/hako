import SwiftUI

enum HandyToolsApplicationModule {
    static let module = HakoApplicationModule(
        application: .handyTools, category: .development, subtitle: "实用小工具", icon: .asset("HandyToolsIcon"),
        destination: { AnyView(HandyToolsView()) }, register: { registration in
        registration.pins.append { registry in
            for tool in HandyTool.all {
                let page = tool.page
                registry.register(applicationID: page.applicationID, route: page.route,
                    icon: { _ in AnyView(Image(systemName: tool.symbol)) }) { _ in
                    AnyView(HandyToolView(tool: tool))
                }
            }
        }
    })
}

struct HandyTool: Identifiable {
    let id: String
    let title: String
    let subtitle: String
    let symbol: String
    let content: @MainActor () -> AnyView

    static let all = [
        HandyTool(id: "randomString", title: "随机字符串", subtitle: "自定义长度与字符类型，一键生成并复制",
                  symbol: "shuffle", content: { AnyView(HandyToolsRandomStringView()) }),
        HandyTool(id: "qrScanner", title: "二维码扫描器", subtitle: "扫描二维码，获取并复制文本",
                  symbol: "qrcode.viewfinder", content: { AnyView(HandyToolsQRScannerView()) }),
        HandyTool(id: "qrGenerator", title: "二维码生成器", subtitle: "将文本或网址生成二维码，保存到相册",
                  symbol: "qrcode", content: { AnyView(HandyToolsQRCodeView()) }),
        HandyTool(id: "rsaKeys", title: "RSA 密钥", subtitle: "生成密钥对，或从私钥生成公钥",
                  symbol: "key", content: { AnyView(HandyToolsRSAView()) })
    ]

    var page: HakoPinnedPage {
        HakoPinnedPage(applicationID: HakoApplications.Application.handyTools.rawValue,
                       route: id, key: "main", title: title, subtitle: "", symbol: symbol)
    }
}
