import Foundation

@MainActor
enum WorkshopShareContributor {
    static func routes() -> [HakoShareRoute] {
        let store = WorkshopRuntime.shared.store
        let routes = store.sharingRoutes()
        for route in routes {
            if let catalog = store.sharingCatalog(for: route) {
                do { try HakoShareWorkshopCache.save(catalog, route: route) }
                catch { HakoLog.record(.codeWorkshop, .warning, "分享会话缓存尚未同步", detail: "稍后重新打开 Hako 可重试。") }
            }
        }
        return routes
    }

    static func importImages() async {
        do {
            let inbox = try HakoShareInbox.shared()
            let items = try await Task.detached(priority: .utility) { try inbox.items() }.value
            let store = WorkshopRuntime.shared.store
            for item in items where item.destination == .workshop {
                guard let delivery = try inbox.delivery(for: item.id), delivery.state == .sent,
                      let target = delivery.target,
                      store.sharingRoutes().contains(where: { $0.id == target.routeID }) else { continue }
                let images = try await Task.detached(priority: .utility) { try inbox.images(for: item) }.value
                for image in images { try store.saveImage(WorkshopPhoto(id: image.id.uuidString.lowercased(), data: image.data)) }
                try inbox.remove(item.id)
            }
        } catch {
            HakoLog.record(.codeWorkshop, .warning, "分享图片暂未导入本机缓存", detail: "分享记录已保留，稍后重试。")
        }
    }
}
