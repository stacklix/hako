import SwiftUI

enum InvestmentReferenceApplicationModule {
    static let module = HakoApplicationModule(
        application: .investmentReference, category: .finance, subtitle: "指数 · 自选 · 日历 · 数据助手", icon: .asset("InvestmentReferenceIcon"),
        applicationID: "investment-reference",
        credentials: [
            .init(title: "长桥", fields: [
                .init(key: "longbridge.app-key", title: "App Key"),
                .init(key: "longbridge.app-secret", title: "App Secret"),
                .init(key: "longbridge.access-token", title: "模拟账户 Access Token")
            ], validatorID: "investment.longbridge"),
            .init(title: "Tushare Pro", fields: [.init(key: "tushare.token", title: "API Token")], validatorID: "investment.tushare"),
            .init(title: "Twelve Data", fields: [.init(key: "twelve-data.api-key", title: "API Key")], validatorID: "investment.twelve-data")
        ], destination: { AnyView(InvestmentReferenceView()) }, register: { registration in
            registration.backups.append { $0.registerBackupScopes(FinanceDataBackup.scopes) }
            registration.remoteNotifications.append { registry in
                registry.register(for: .investmentReference, receive: {
                    await FinanceMonitorStore.shared.refresh(force: true)
                }, open: { id in
                    FinanceMonitorStore.shared.requestedEventID = id
                    FinanceMonitorStore.shared.openNotifications = true
                })
            }
        })
}
