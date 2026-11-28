import SwiftUI

enum SwissArmyKnifeApplicationModule {
    static let module = HakoApplicationModule(
        application: .swissArmyKnife, category: .development, subtitle: "实用小工具", icon: .asset("SwissArmyKnifeIcon"),
        destination: { AnyView(SwissArmyKnifeView()) })
}
