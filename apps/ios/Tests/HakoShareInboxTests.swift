import Foundation

@main
struct HakoShareInboxTests {
    static func main() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("hako-share-tests-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let inbox = HakoShareInbox(root: root)
        try testWorkshopCatalogCache(inbox: inbox, root: root)
        testConnectionFailures()
        let firstImage = HakoSharedImage(id: UUID(), data: Data([1, 2, 3]))
        let item = try inbox.save(images: [firstImage], text: "保留说明", destination: .investment)
        try check(inbox.items() == [item])
        try check(inbox.images(for: item) == [firstImage])
        try inbox.setDestination(.workshop, for: item)
        let changed = try inbox.items()[0]
        precondition(changed.destination == .workshop && changed.text == item.text && changed.imageIDs == item.imageIDs)
        expectFailure { _ = try inbox.images(for: item) }
        try check(inbox.images(for: changed) == [firstImage])
        let target = HakoShareWorkshopTarget(routeID: "computer:public", applicationID: "project", applicationName: "项目",
            threadID: "thread", title: "会话", operationID: nil)
        let parameters = target.parameters(item: changed)
        precondition(target.method == "turn.start" && parameters["threadId"] as? String == "thread")
        precondition(parameters["requestId"] as? String == item.id.uuidString.lowercased())
        precondition(parameters["imageIds"] as? [String] == [firstImage.id.uuidString.lowercased()])
        let queued = HakoShareWorkshopTarget(routeID: target.routeID, applicationID: target.applicationID,
            applicationName: target.applicationName, threadID: target.threadID, title: target.title, operationID: "operation")
        precondition(queued.method == "message.queue" && queued.parameters(item: changed)["operationId"] as? String == "operation")
        var receipt = HakoShareDelivery(state: .prepared, target: queued)
        try inbox.saveDelivery(receipt, for: item.id)
        receipt.state = .unconfirmed
        try inbox.saveDelivery(receipt, for: item.id)
        try check(inbox.delivery(for: item.id) == receipt, "An unknown acknowledgement retains the original target and request identity")

        let staging = root.appendingPathComponent(".staging-incomplete", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        try Data("incomplete".utf8).write(to: staging.appendingPathComponent("item.json"))
        try check(inbox.items().count == 1, "Unpublished imports must never appear")

        expectFailure { _ = try inbox.save(images: [], text: "", destination: .investment) }
        expectFailure { _ = try inbox.save(images: [firstImage, firstImage], text: "", destination: .investment) }
        expectFailure { _ = try inbox.save(images: [firstImage], text: String(repeating: "字", count: 4_001), destination: .investment) }
        expectFailure { _ = try inbox.save(images: (0..<4).map { _ in .init(id: UUID(), data: Data([1])) }, text: "", destination: .workshop) }
        expectFailure { _ = try inbox.save(images: [.init(id: UUID(), data: Data(count: 2_000_001))], text: "", destination: .investment) }

        let brokenID = UUID()
        let broken = root.appendingPathComponent(brokenID.uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("broken".utf8).write(to: broken.appendingPathComponent("item.json"))
        let listing = try inbox.listing()
        precondition(listing.items.count == 1 && listing.unreadableIDs == [brokenID], "Corrupt entries must not hide valid shares")
        try inbox.remove(brokenID)
        try inbox.remove(item.id)
        try inbox.remove(item.id)
        try check(inbox.items().isEmpty)

        let imageItem = try inbox.save(images: [firstImage], text: "", destination: .investment)
        let imagePath = root.appendingPathComponent(imageItem.id.uuidString.lowercased()).appendingPathComponent(firstImage.id.uuidString.lowercased() + ".jpg")
        try Data().write(to: imagePath)
        expectFailure { _ = try inbox.images(for: imageItem) }
        try inbox.remove(imageItem.id)
        for _ in 0..<HakoShareInbox.maximumItems { _ = try inbox.save(images: [.init(id: UUID(), data: Data([1]))], text: "", destination: .workshop) }
        expectFailure { _ = try inbox.save(images: [firstImage], text: "", destination: .investment) }
        print("Hako share inbox tests passed")
    }

    private static func testConnectionFailures() {
        let route = HakoShareRoute(id: "computer:public", name: "N100 · 外网", baseURL: URL(string: "https://example.com:8443")!,
            headers: ["X-App-Token": "do-not-expose"], computerID: "computer", local: false)
        let tls = NSError(domain: NSURLErrorDomain, code: URLError.secureConnectionFailed.rawValue, userInfo: [
            NSLocalizedDescriptionKey: "https://example.com/?token=do-not-expose",
            NSUnderlyingErrorKey: NSError(domain: NSOSStatusErrorDomain, code: -9807),
            "_kCFStreamErrorDomainKey": 3, "_kCFStreamErrorCodeKey": -9807
        ])
        let message = HakoShareConnectionFailure.message(tls, route: route)
        precondition(message.contains("TLS") && message.contains("NSURLErrorDomain -1200") && message.contains("-9807"))
        precondition(message.contains("example.com:8443") && message.contains("CFStream 3/-9807"),
                     "A share failure must identify its actual endpoint and numeric TLS diagnostics")
        precondition(!message.contains("do-not-expose") && !message.contains("https://"), "Network diagnostics must not echo authenticated URLs")
        let changedRoute = HakoShareRoute(id: route.id, name: route.name,
            baseURL: URL(string: "https://another.example.net:9443")!, headers: route.headers,
            computerID: route.computerID, local: false)
        let changedMessage = HakoShareConnectionFailure.message(tls, route: changedRoute)
        precondition(changedMessage.contains("another.example.net:9443") && !changedMessage.contains("example.com"),
                     "Changing the configured endpoint must update the failure hint even when the route ID is unchanged")
        let untrustedFields = NSError(domain: NSURLErrorDomain, code: URLError.secureConnectionFailed.rawValue, userInfo: [
            "_kCFStreamErrorDomainKey": "do-not-expose", "_kCFStreamErrorCodeKey": "do-not-expose"
        ])
        precondition(!HakoShareConnectionFailure.message(untrustedFields, route: route).contains("do-not-expose"),
                     "Only numeric CFStream metadata may be displayed")
        let cert = HakoShareConnectionFailure.message(URLError(.serverCertificateUntrusted), route: route)
        precondition(cert.contains("证书") && cert.contains("信任链"))
        let auth = HakoShareConnectionFailure.message(tls, route: route, status: 401)
        precondition(auth.contains("外网认证未通过") && auth.contains("HTTP 401") && !auth.contains("TLS"))
        let timeout = HakoShareConnectionFailure.message(URLError(.timedOut), route: route)
        precondition(timeout.contains("超时") && !timeout.contains("TLS"))
        let decoding = DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "do-not-expose"))
        precondition(HakoShareConnectionFailure.message(decoding, route: route).contains("数据无法解析"))
    }

    private static func testWorkshopCatalogCache(inbox: HakoShareInbox, root: URL) throws {
        let catalog = HakoShareWorkshopCatalog(applications: [
            .init(id: "blog", name: "blog", path: "/blog"),
            .init(id: "hako", name: "Hako", path: "/hako"),
            .init(id: "empty", name: "Empty", path: "/empty")
        ], sessions: [
            .init(id: "old", title: "Older", applicationId: "blog", updatedAt: 100, lastSentAt: 100,
                state: "idle", operationId: nil, access: nil),
            .init(id: "recent", title: "Recent", applicationId: "hako", updatedAt: 300, lastSentAt: 200,
                state: "running", operationId: "operation", access: .init(state: "available"))
        ], nextCursor: "page-two")
        precondition(catalog.orderedApplications.map(\.id) == ["hako", "blog", "empty"], "Default project follows recent conversation updates, not configuration order")
        let sent = HakoShareWorkshopCatalog(applications: catalog.applications, sessions: catalog.sessions + [
            .init(id: "sent", title: "Just sent", applicationId: "blog", updatedAt: 50, lastSentAt: 400,
                state: "idle", operationId: nil, access: nil)
        ], nextCursor: nil)
        precondition(sent.orderedApplications.first?.id == "blog")
        let empty = HakoShareWorkshopCatalog(applications: catalog.applications, sessions: [], nextCursor: nil)
        precondition(empty.orderedApplications.map(\.id) == catalog.applications.map(\.id), "Ties preserve source order")
        let key = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
        let now = Date()
        try check(inbox.workshopCatalog(key: key) == nil)
        try inbox.saveWorkshopCatalog(.init(catalog: catalog, savedAt: now), key: key)
        let restored = try inbox.workshopCatalog(key: key)!
        precondition(restored.catalog.orderedApplications.first?.id == "hako" && restored.catalog.nextCursor == "page-two")
        precondition(restored.catalog.sessions.last?.operationId == "operation")
        try check(inbox.workshopCatalog(key: other) == nil, "Different connections cannot read each other's catalogs")
        try inbox.saveWorkshopCatalog(.init(catalog: empty, savedAt: now.addingTimeInterval(-1)), key: key)
        try check(inbox.workshopCatalog(key: key)?.catalog.sessions.count == 2, "An older snapshot cannot overwrite newer data")
        try check(inbox.items().isEmpty, "Catalogs are independent from screenshot inbox records and quota")
        expectFailure { _ = try inbox.workshopCatalog(key: "../escape") }
        let path = root.appendingPathComponent(".catalog-" + key + ".json")
        try Data("broken".utf8).write(to: path)
        expectFailure { _ = try inbox.workshopCatalog(key: key) }
        try inbox.saveWorkshopCatalog(.init(catalog: catalog, savedAt: now), key: key)
        try check(inbox.workshopCatalog(key: key)?.catalog.sessions.count == 2, "A successful refresh repairs a corrupt cache")
    }

    private static func check(_ condition: @autoclosure () throws -> Bool, _ message: String = "Check failed") rethrows {
        let result = try condition()
        precondition(result, message)
    }

    private static func expectFailure(_ action: () throws -> Void) {
        do { try action(); preconditionFailure("Expected failure") } catch { }
    }
}
