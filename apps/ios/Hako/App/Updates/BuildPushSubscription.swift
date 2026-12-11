import Combine
import UIKit
import UserNotifications

@MainActor
final class BuildPushSubscription: ObservableObject {
    static let shared = BuildPushSubscription()
    private let defaults = UserDefaults.standard
    private let idKey = "hako.buildPush.id"
    private var busy = false
    private var deviceToken: Data?
    private let registration = HakoPushDeviceRegistration(defaults: .standard)

    @Published var buildsRequested = false
    @Published var financeRequested = false
    var financeEventID: String?
    @Published private(set) var buildsRequestID = UUID()
    @Published private(set) var buildNotice: BuildCenterNotice?
    @Published private(set) var workshopNavigation = WorkshopNotificationNavigation()
    var workshopRequested: Bool { workshopNavigation.awaitingHost }
    var workshopNavigationID: UUID { workshopNavigation.id }
    var workshopLink: WorkshopPushNotice? { workshopNavigation.notice }
    @Published private(set) var workshopBanner: WorkshopPushNotice?
    private var bannerDismissal: Task<Void, Never>?
    private var displayedNotices: Set<String> = []

    func presentWorkshopNotice(_ notice: WorkshopPushNotice) {
        guard displayedNotices.insert(notice.id).inserted else { return }
        if displayedNotices.count > 200 { displayedNotices = [notice.id] }
        // Retained conversations do not count; only the foreground page suppresses its own banner.
        guard !HakoApplications.notifications.isViewing(notice, for: .codeWorkshop) else { return }
        bannerDismissal?.cancel()
        workshopBanner = notice
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        bannerDismissal = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            if self?.workshopBanner?.id == notice.id { self?.workshopBanner = nil }
        }
    }
    func dismissWorkshopNotice() { bannerDismissal?.cancel(); workshopBanner = nil }
    func openWorkshopNotice(_ notice: WorkshopPushNotice?) {
        HakoDiagnosticStore.shared.breadcrumb("通知请求进入完整会话")
        dismissWorkshopNotice()
        HakoPinPresenter.shared.navigateAfterDismissing { [weak self] in
            self?.workshopNavigation.request(notice)
        }
    }

    func workshopHostReady(_ requestID: UUID) { workshopNavigation.hostReady(requestID) }

    func workshopDestinationDisplayed(ownerID: UUID, computerID: String, threadID: String?, operationID: String?) {
        workshopNavigation.displayed(ownerID: ownerID, computerID: computerID, threadID: threadID, operationID: operationID)
    }

    private init() { }

    // Acquiring a system token must not require a Hako/Sora login.
    func prepareDeviceRegistration() async throws -> Data {
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            guard try await center.requestAuthorization(options: [.alert, .sound]) else { throw URLError(.userAuthenticationRequired) }
        } else if ![UNAuthorizationStatus.authorized, .provisional, .ephemeral].contains(settings.authorizationStatus) {
            throw URLError(.userAuthenticationRequired)
        }
        UIApplication.shared.registerForRemoteNotifications()
        let deadline = Date().addingTimeInterval(10)
        while deviceToken == nil && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        guard let deviceToken else { throw URLError(.timedOut) }
        return deviceToken
    }

    // Called only after the user explicitly enables a sub-app's notifications.
    func prepareHakoRegistration() async throws {
        let context = ConsoleClient.shared.requestContext
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            guard try await center.requestAuthorization(options: [.alert, .sound]) else { throw URLError(.userAuthenticationRequired) }
        } else if settings.authorizationStatus != .authorized && settings.authorizationStatus != .provisional && settings.authorizationStatus != .ephemeral {
            throw URLError(.userAuthenticationRequired)
        }
        UIApplication.shared.registerForRemoteNotifications()
        let deadline = Date().addingTimeInterval(10)
        while deviceToken == nil && Date() < deadline {
            try await Task.sleep(nanoseconds: 100_000_000)
            guard ConsoleClient.shared.requestContext == context else { throw CancellationError() }
        }
        guard let token = deviceToken, ConsoleClient.shared.requestContext == context else { throw URLError(.timedOut) }
        try await registerHakoDevice(token, force: true)
    }

    func requestBuilds(_ notice: BuildCenterNotice?) {
        HakoPinPresenter.shared.navigateAfterDismissing { [weak self] in
            self?.buildNotice = notice
            self?.buildsRequestID = UUID()
            self?.buildsRequested = true
        }
    }

    func consumeBuildNotice(_ id: String) {
        if buildNotice?.id == id { buildNotice = nil }
    }

    func syncBuildService() async {
        if let token = deviceToken { await register(token) }
    }

    func refresh() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .notDetermined:
            do {
                guard try await center.requestAuthorization(options: [.alert, .sound]) else { return }
            } catch {
                HakoLog.record(.hako, .error, "无法请求构建通知权限")
                return
            }
        case .authorized, .provisional, .ephemeral:
            break
        case .denied:
            return
        @unknown default:
            return
        }
        UIApplication.shared.registerForRemoteNotifications()
    }

    func registerWithHako(_ token: Data) async {
        deviceToken = token
        RemoteNotificationRegistration.receivedDeviceToken(token)
        await syncHako()
    }

    func syncHako() async {
        let console = ConsoleClient.shared
        guard console.authenticated, !console.logoutPending, let token = deviceToken else { return }
        do {
            try await registerHakoDevice(token)
        } catch let error as ServerHTTPError where error.status == 404 {
            // The configured Hako server is running a release without notification registration.
        } catch is CancellationError {
        } catch {
            HakoLog.record(.hako, .error, "Hako 通知设备登记暂未同步，下次打开 Hako 时会重试")
        }
    }

    private func registerHakoDevice(_ token: Data, force: Bool = false) async throws {
        let console = ConsoleClient.shared
        let context = console.requestContext
        let hex = token.map { String(format: "%02x", $0) }.joined()
        let key = (context + "\nproduction\n" + hex).consoleDigest
        try await registration.register(destination: .hako, key: key, force: force, isCurrent: {
            console.authenticated && !console.logoutPending && console.requestContext == context && self.deviceToken == token
        }) {
            // Hako's signed App uses the production APS environment.
            _ = try await console.send("/api/v1/notifications/device", method: "PUT",
                body: ["token": hex, "environment": "production"], logSource: .hako)
        }
    }

    func register(_ token: Data) async {
        deviceToken = token
        guard let subscriptionURL = BuildCenterStore.shared.configuration.connection.appURL(BuildCenterApplication.hako.serviceAppID)?
            .appendingPathComponent("push/subscription") else { return }
        let hexToken = token.map { String(format: "%02x", $0) }.joined()
        let id = defaults.string(forKey: idKey)
            ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        defaults.set(id, forKey: idKey)
        let key = (subscriptionURL.absoluteString + "\n" + id + "\n" + hexToken).consoleDigest
        do {
            try await registration.register(destination: .buildService, key: key, isCurrent: {
                self.deviceToken == token && self.defaults.string(forKey: self.idKey) == id
                    && BuildCenterStore.shared.configuration.connection.appURL(BuildCenterApplication.hako.serviceAppID)?.appendingPathComponent("push/subscription") == subscriptionURL
            }) {
                var request = URLRequest(url: subscriptionURL, timeoutInterval: 15)
                request.httpMethod = "POST"
                request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                request.httpBody = try JSONSerialization.data(withJSONObject: ["id": id, "token": hexToken])
                let (_, response) = try await HTTPTransport.data(for: request, using: URLSession.shared, secrets: [hexToken])
                guard (response as? HTTPURLResponse)?.statusCode == 204 else {
                    throw URLError(.badServerResponse)
                }
            }
        } catch is CancellationError {
        } catch {
            HakoLog.record(.hako, .error, "构建通知订阅暂未同步，下次打开 Hako 时会重试")
        }
    }
}

final class BuildPushDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String,
                     completionHandler: @escaping () -> Void) {
        if !HakoShareAssistantTransfer.reconnect(identifier, completion: {
            Task { @MainActor in
                await ConsoleClient.shared.restore()
                await HakoApplications.processShareReceipts()
                completionHandler()
            }
        }) { completionHandler() }
    }

    func application(_ application: UIApplication,
                     willFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        Task { await BuildPushSubscription.shared.register(deviceToken) }
        Task { await BuildPushSubscription.shared.registerWithHako(deviceToken) }
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        HakoLog.record(.hako, .error, "构建通知设备登记失败，下次打开 Hako 时会重试")
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        let info = notification.request.content.userInfo
        let presentsInForeground = RemoteNotificationPolicy.presentsInForeground(info)
        let workshop = presentsInForeground ? nil : WorkshopPushNotice(info)
        await HakoPushNotifications.shared.record(HakoPushNotifications.notice(notification))
        if info["type"] as? String == "finance_monitor" {
            Task { @MainActor in await HakoApplications.remoteNotifications.receive(.investmentReference) }
        }
        if !presentsInForeground {
            await MainActor.run { if let workshop { BuildPushSubscription.shared.presentWorkshopNotice(workshop) } }
            return []
        }
        return [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping @Sendable () -> Void) {
        let notification = response.notification
        let info = notification.request.content.userInfo
        let destination = RemoteNotificationPolicy.destination(info,
            defaultAction: response.actionIdentifier == UNNotificationDefaultActionIdentifier)
        let historyItem = HakoPushNotifications.notice(notification)
        let workshop = destination == .codeWorkshop ? WorkshopPushNotice(info) : nil
        let build = destination == .builds ? BuildCenterNotice(info) : nil
        DispatchQueue.main.async {
            // UIKit updates its scene snapshot when the response completes.
            defer { completionHandler() }
            HakoPushNotifications.shared.record(historyItem)
            if destination == .investmentReference {
                HakoPinPresenter.shared.navigateAfterDismissing {
                    BuildPushSubscription.shared.financeEventID = info["notificationId"] as? String
                    BuildPushSubscription.shared.financeRequested = true
                }
                return
            }
            if destination == .codeWorkshop {
                BuildPushSubscription.shared.openWorkshopNotice(workshop)
                return
            }
            guard destination == .builds else { return }
            HakoLog.record(.hako, "收到构建通知点按")
            BuildPushSubscription.shared.requestBuilds(build)
        }
    }
}
