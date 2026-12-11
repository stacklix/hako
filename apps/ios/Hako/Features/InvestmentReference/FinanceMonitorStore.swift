import Combine
import Foundation

@MainActor final class FinanceMonitorStore: ObservableObject {
    static let shared = FinanceMonitorStore()
    @Published private(set) var snapshot: FinanceMonitorSnapshot?
    @Published private(set) var busy = false
    @Published private(set) var error: String?
    @Published var requestedEventID: String?
    @Published var openNotifications = false
    private var accountChange: AnyCancellable?
    private var context = ""
    private var account = ""
    private var loadedAt: Date?
    private var generation = UUID()
    private let authentication: any AuthenticatedServerAccess
    init(authentication: (any AuthenticatedServerAccess)? = nil) {
        self.authentication = authentication ?? AuthenticatedServerService.shared
        context = self.authentication.requestContext
        account = self.authentication.serverURL + "\n" + self.authentication.username
        accountChange = self.authentication.changes.sink { [weak self] _ in
            // The host publishes objectWillChange before assigning its values.
            Task { @MainActor in self?.authenticationChanged() }
        }
    }
    private func authenticationChanged() {
        guard context != authentication.requestContext else { return }
        context = authentication.requestContext
        let nextAccount = authentication.serverURL + "\n" + authentication.username
        snapshot = nil; loadedAt = nil; error = nil; generation = UUID(); busy = false
        if account != nextAccount { requestedEventID = nil; openNotifications = false }
        account = nextAccount
        if authentication.authenticated { Task { await refresh(force: true) } }
    }
    var rules: [FinanceMonitorRule] { snapshot?.rules ?? [] }
    var events: [FinanceMonitorEvent] { snapshot?.notifications ?? [] }
    var checks: [FinanceMonitorCheck] { snapshot?.checks ?? [] }
    var unreadCount: Int { snapshot?.unreadCount ?? 0 }
    var scopeKey: String { authentication.requestContext }
    func rules(for watch: ReferenceWatch) -> [FinanceMonitorRule] { rules.filter { $0.instrument.matches(watch) } }
    func check(for watch: ReferenceWatch) -> FinanceMonitorCheck? { checks.first { $0.instrument.matches(watch) } }

    private func request(_ path: String, method: String = "GET", body: [String: Any]? = nil, namespace: String = "finance-monitor") async throws -> Data {
        let expected = authentication.requestContext
        guard authentication.authenticated else { throw HakoError(message: "请先登录 Hako 服务器，再管理监控和金融通知。") }
        do {
            let data = try await authentication.send("/api/v1/" + namespace + "/" + path, method: method, body: body, logSource: .investmentReference)
            guard expected == authentication.requestContext else { throw CancellationError() }
            return data
        } catch {
            guard expected == authentication.requestContext else { throw CancellationError() }
            if let server = error as? ServerHTTPError {
                switch server.code {
                case "finance_rule_conflict": throw HakoError(message: "规则已在其他位置修改，请刷新后再编辑。")
                case "duplicate_monitor_price": throw HakoError(message: "已有相同类型、条件和阈值的监控，请编辑原规则。")
                case "invalid_finance_monitor_rule": throw HakoError(message: "请检查阈值、市场和监控设置。最多支持 6 位小数，跌幅阈值须小于 100%。")
                case "finance_check_not_retryable": throw HakoError(message: "仅能在该五分钟轮次结束前重查失败或未确认的检查；后续轮次会自动检查。")
                case "finance_delivery_not_retryable": throw HakoError(message: "此推送已受理或正在处理，不能重复发送。")
                case "finance_notification_not_found": throw HakoError(message: "未找到这条金融通知，请核对当前登录的 Hako 服务器。")
                default:
                    if server.status == 404 { throw HakoError(message: "服务端尚未提供金融监控接口，请先更新服务端。") }
                    throw server
                }
            }
            throw error
        }
    }
    func refresh(force: Bool = false) async {
        guard !busy else { return }
        if !force, let loadedAt, Date().timeIntervalSince(loadedAt) < 30 { return }
        let current = generation
        busy = true; defer { if generation == current { busy = false } }
        do {
            let value = try JSONDecoder().decode(FinanceMonitorSnapshot.self, from: await request("state"))
            guard generation == current else { return }
            guard value.protocolVersion == 2 else { throw HakoError(message: "金融监控协议不匹配，请更新服务端和应用。") }
            snapshot = value; error = nil; loadedAt = .now
        } catch is CancellationError { }
        catch is DecodingError { self.error = "金融监控数据格式不匹配，请确认服务端已升级到盘中监控版本。" }
        catch { self.error = error.localizedDescription }
    }
    func save(_ rule: FinanceMonitorRule) async throws {
        guard rule.validPrice else { throw HakoError(message: "请输入有效监控阈值，最多支持 6 位小数；跌幅须小于 100%。") }
        let body = try JSONSerialization.jsonObject(with: JSONEncoder().encode(rule)) as? [String: Any]
        let path = rule.revision == 0 ? "rules" : "rules/" + rule.id
        _ = try await request(path, method: rule.revision == 0 ? "POST" : "PUT", body: body)
        await refreshAfterWrite()
    }
    func remove(_ rule: FinanceMonitorRule) async throws {
        _ = try await request("rules/" + rule.id, method: "DELETE", body: ["revision": rule.revision])
        await refreshAfterWrite()
    }
    func markRead(_ event: FinanceMonitorEvent) async {
        guard event.readAt == 0 else { return }
        do {
            _ = try await request("notifications/read", method: "POST", body: ["ids": [event.id]])
            if let index = snapshot?.notifications.firstIndex(where: { $0.id == event.id }), snapshot?.notifications[index].readAt == 0 {
                snapshot?.notifications[index].readAt = Int64(Date().timeIntervalSince1970 * 1000)
                snapshot?.unreadCount = max(0, unreadCount - 1)
            }
            await refreshAfterWrite()
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }
    func markAllRead() async {
        guard let boundary = snapshot?.serverTime else { return }
        do { _ = try await request("notifications/read", method: "POST", body: ["through": boundary]); await refreshAfterWrite() }
        catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }
    func moreEvents() async {
        guard let cursor = snapshot?.nextCursor, !cursor.isEmpty, !busy else { return }
        let current = generation
        busy = true; defer { if generation == current { busy = false } }
        struct Page: Decodable { let notifications: [FinanceMonitorEvent]; let nextCursor: String; let unreadCount: Int }
        do {
            let page = try JSONDecoder().decode(Page.self, from: await request("notifications?cursor=" + cursor))
            guard generation == current else { return }
            let known = Set(events.map(\.id))
            snapshot?.notifications.append(contentsOf: page.notifications.filter { !known.contains($0.id) })
            snapshot?.nextCursor = page.nextCursor; snapshot?.unreadCount = page.unreadCount
        } catch is CancellationError { }
        catch { self.error = error.localizedDescription }
    }
    func event(id: String, force: Bool = false) async -> FinanceMonitorEvent? {
        if !force, let event = events.first(where: { $0.id == id }) { return event }
        guard id.range(of: #"^[A-Za-z0-9_-]{1,80}$"#, options: .regularExpression) != nil else { return nil }
        struct Result: Decodable { let notification: FinanceMonitorEvent }
        do { return try JSONDecoder().decode(Result.self, from: await request("notifications/" + id)).notification }
        catch is CancellationError { return nil }
        catch { self.error = error.localizedDescription; return nil }
    }
    func retry(check: FinanceMonitorCheck) async throws {
        _ = try await request("checks/" + check.id + "/retry", method: "POST", body: [:]); await refreshAfterWrite()
    }
    func retry(delivery: FinanceMonitorDelivery) async throws {
        _ = try await request("deliveries/" + delivery.id + "/retry", method: "POST", body: [:]); await refreshAfterWrite()
    }
    func setPermission(_ application: FinanceMonitorApplication, enabled: Bool) async throws {
        _ = try await request(application.id, method: "PATCH", body: ["financeMonitorEnabled": enabled], namespace: "applications")
        await refreshAfterWrite()
    }
    private func refreshAfterWrite() async {
        let current = generation
        while busy, current == generation {
            do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
        }
        guard current == generation else { return }
        await refresh(force: true)
    }
}
