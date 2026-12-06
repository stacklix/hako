import Combine
import Foundation
import UniformTypeIdentifiers

@MainActor
final class ShareComposer: ObservableObject {
    enum ConversationChoice: Hashable { case none, new, session(String) }
    @Published var images: [HakoSharedImage] = []
    @Published var text = ""
    @Published var destination = HakoShareDestination.investment
    @Published var routeID = ""
    @Published var applicationID = ""
    @Published private(set) var routes: [HakoShareRoute] = []
    @Published private(set) var catalog: HakoShareWorkshopCatalog?
    @Published private(set) var selectedTarget: HakoShareWorkshopTarget?
    @Published private(set) var loading = true
    @Published private(set) var loadingCatalog = false
    @Published private(set) var sending = false
    @Published private(set) var completed = false
    @Published private(set) var progress = "正在读取截图…"
    @Published private(set) var reply = ""
    @Published private(set) var issue: String?
    @Published private(set) var pending: [HakoShareItem] = []
    @Published private(set) var unreadableIDs: [UUID] = []
    @Published private(set) var item: HakoShareItem?
    private var client: HakoShareWorkshopClient?
    private var sendTask: Task<Void, Never>?
    private var catalogRevision = UUID()
    private var catalogRouteID = ""
    private var automaticApplicationID: String?
    private var catalogIsFresh = false

    var conversationChoice: ConversationChoice {
        guard let target = selectedTarget else { return .none }
        return target.threadID.isEmpty ? .new : .session(target.threadID)
    }

    var availableSessions: [HakoShareWorkshopCatalog.Session] {
        (catalog?.sessions ?? []).filter { $0.applicationId == applicationID }.sorted {
            let left = max($0.updatedAt, $0.lastSentAt), right = max($1.updatedAt, $1.lastSentAt)
            return left == right ? $0.id < $1.id : left > right
        }
    }

    func chooseConversation(_ choice: ConversationChoice) {
        guard item == nil, !sending else { return }
        switch choice {
        case .none: selectedTarget = nil
        case .new: selectNewConversation()
        case .session(let id):
            if let session = availableSessions.first(where: { $0.id == id }) { select(session) }
        }
    }

    var canSend: Bool {
        !loading && !sending && !completed && !images.isEmpty && images.count <= destination.maximumImageCount &&
        text.utf16.count <= 4_000 && (destination == .investment ||
            ((item != nil || catalogIsFresh) && selectedTarget != nil && selectedTarget?.routeID == routeID && selectedTarget?.applicationID == applicationID))
    }

    func projectChanged() {
        if item == nil, selectedTarget?.applicationID != applicationID { selectedTarget = nil }
    }

    func selectApplication(_ id: String) {
        applicationID = id
        automaticApplicationID = nil
        projectChanged()
    }

    private func showCatalog(_ value: HakoShareWorkshopCatalog) {
        let useDefault = applicationID.isEmpty || automaticApplicationID == applicationID ||
            !value.applications.contains(where: { $0.id == applicationID })
        catalog = value
        if useDefault, item == nil {
            applicationID = value.orderedApplications.first?.id ?? ""
            automaticApplicationID = applicationID
            projectChanged()
        }
        if item == nil, let target = selectedTarget, !target.threadID.isEmpty {
            if let session = value.sessions.first(where: { $0.id == target.threadID && $0.applicationId == applicationID }),
               session.access?.state != "occupied" {
                selectedTarget = .init(routeID: routeID, applicationID: target.applicationID, applicationName: target.applicationName,
                    threadID: target.threadID, title: session.title, operationID: session.running ? session.operationId : nil)
            } else { selectedTarget = nil }
        }
    }

    private func showCachedCatalog(for route: HakoShareRoute) {
        guard catalogRouteID != route.id else { return }
        catalogRouteID = route.id
        catalog = nil; catalogIsFresh = false
        if item == nil { applicationID = ""; automaticApplicationID = nil; selectedTarget = nil }
        if let cached = HakoShareWorkshopCache.load(route) { showCatalog(cached) }
    }

    func load(_ providers: [NSItemProvider], initialText: String) async {
        do {
            let settings = try HakoShareKeychain.load(HakoShareSettings.self, account: "settings")
            routes = settings?.routes ?? []
            routeID = routes.first(where: { !$0.local })?.id ?? routes.first?.id ?? ""
            if let saved = UserDefaults(suiteName: HakoShareInbox.group)?.string(forKey: "share.destination"),
               let value = HakoShareDestination(rawValue: saved) { destination = value }
            if let route = routes.first(where: { $0.id == routeID }) { showCachedCatalog(for: route) }
            text = String(initialText.prefix(4_000))
            let inbox = try HakoShareInbox.shared()
            let listing = try inbox.listing()
            unreadableIDs = listing.unreadableIDs
            for item in listing.items {
                do { if try inbox.delivery(for: item.id)?.state != .sent { pending.append(item) } }
                catch { unreadableIDs.append(item.id) }
            }
            images = try await HakoIncomingImages.read(providers)
            try Task.checkCancellation()
        } catch is CancellationError { }
        catch { issue = error.localizedDescription }
        loading = false
        if destination == .workshop { await loadCatalog() }
    }

    func loadCatalog(more: Bool = false) async {
        guard !sending, destination == .workshop, let route = routes.first(where: { $0.id == routeID }) else { return }
        showCachedCatalog(for: route)
        let revision = UUID(); catalogRevision = revision
        loadingCatalog = true; issue = nil
        defer { if catalogRevision == revision { loadingCatalog = false } }
        client?.close()
        let connection = HakoShareWorkshopClient(route: route)
        client = connection
        do {
            let page = try await connection.catalog(cursor: more ? catalog?.nextCursor : nil)
            guard catalogRevision == revision, routeID == route.id else { return }
            if more, let previous = catalog {
                var seen = Set(previous.sessions.map(\.id))
                showCatalog(.init(applications: page.applications.isEmpty ? previous.applications : page.applications,
                    sessions: previous.sessions + page.sessions.filter { seen.insert($0.id).inserted }, nextCursor: page.nextCursor))
            } else { showCatalog(page) }
            catalogIsFresh = true
            if let catalog { try? HakoShareWorkshopCache.save(catalog, route: route) }
        } catch is CancellationError { }
        catch {
            if catalogRevision == revision {
                let retained = catalog == nil ? "" : "当前显示的是缓存会话，实时状态尚未更新。\n"
                issue = retained + HakoShareConnectionFailure.message(error, route: route)
            }
        }
    }

    func select(_ session: HakoShareWorkshopCatalog.Session) {
        guard item == nil, session.access?.state != "occupied",
              let app = catalog?.applications.first(where: { $0.id == session.applicationId }) else { return }
        automaticApplicationID = nil
        selectedTarget = .init(routeID: routeID, applicationID: app.id, applicationName: app.name,
            threadID: session.id, title: session.title, operationID: session.running ? session.operationId : nil)
    }

    func selectNewConversation() {
        guard item == nil, let app = catalog?.applications.first(where: { $0.id == applicationID }) else { return }
        automaticApplicationID = nil
        selectedTarget = .init(routeID: routeID, applicationID: app.id, applicationName: app.name,
            threadID: "", title: text.isEmpty ? "截图分享" : String(text.prefix(24)), operationID: nil)
    }

    func resume(_ saved: HakoShareItem) async {
        guard !sending else { return }
        do {
            let inbox = try HakoShareInbox.shared()
            let images = try await Task.detached(priority: .userInitiated) { try inbox.images(for: saved) }.value
            let delivery = try inbox.delivery(for: saved.id)
            self.images = images; text = saved.text; destination = saved.destination; item = saved
            selectedTarget = delivery?.target
            if let target = delivery?.target { routeID = target.routeID; applicationID = target.applicationID }
            issue = nil
            if saved.destination == .workshop, !routes.contains(where: { $0.id == routeID }) {
                issue = "原会话的电脑连接已被移除。请在 Hako 中恢复该连接，再重试原消息。"
            }
        } catch { issue = error.localizedDescription }
    }

    func send() {
        guard canSend else { return }
        sending = true; issue = nil
        let photos = images, message = text, destination = destination, target = selectedTarget
        sendTask = Task { [self] in
            defer { sending = false; sendTask = nil; client?.close(); client = nil }
            do {
                let inbox = try HakoShareInbox.shared()
                let saved: HakoShareItem
                if let item { saved = item }
                else {
                    saved = try await Task.detached(priority: .userInitiated) {
                        try inbox.save(images: photos, text: message, destination: destination)
                    }.value
                    item = saved
                    try inbox.saveDelivery(.init(state: .prepared, target: destination == .workshop ? target : nil), for: saved.id)
                }
                if destination == .workshop {
                    guard let target, let route = routes.first(where: { $0.id == target.routeID }) else { throw HakoShareError("请先选择可用的电脑与会话。") }
                    client?.close()
                    let connection = HakoShareWorkshopClient(route: route); client = connection
                    _ = try await connection.send(item: saved, images: photos, target: target, inbox: inbox) { [weak self] in self?.progress = $0 }
                    reply = target.operationID == nil ? "图片和说明已发送到「\(target.title)」。" : "图片和说明已加入「\(target.title)」的消息队列。"
                } else {
                    let result = try await ShareInvestmentAssistant.send(item: saved, images: photos, inbox: inbox) { [weak self] in self?.progress = $0 }
                    reply = result.text
                }
                completed = true
                UserDefaults(suiteName: HakoShareInbox.group)?.set(destination.rawValue, forKey: "share.destination")
            } catch is CancellationError { issue = "已停止，截图及本次请求已保留，可稍后重试。" }
            catch { issue = error.localizedDescription }
        }
    }

    func stop() { progress = "正在停止…"; sendTask?.cancel(); client?.close() }
    func close() { stop(); catalogRevision = UUID(); client?.close() }

    func discard(_ id: UUID) async {
        guard !sending else { return }
        do {
            let inbox = try HakoShareInbox.shared()
            try await Task.detached(priority: .utility) { try inbox.remove(id) }.value
            pending.removeAll { $0.id == id }; unreadableIDs.removeAll { $0 == id }
            if item?.id == id {
                item = nil; images = []; text = ""; selectedTarget = nil
                issue = "这条分享已删除，请关闭面板后重新分享截图。"
            }
        } catch { issue = "删除失败，原分享仍保留。" }
    }
}
