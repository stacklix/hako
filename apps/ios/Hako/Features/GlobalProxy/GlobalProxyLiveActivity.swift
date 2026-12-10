import ActivityKit
import UIKit

@MainActor enum GlobalProxyLiveActivity {
    private static var publishers: [String: ProxyActivityPublisher] = [:]

    // The host owns the activities it creates. Confirmed provider responses
    // must update them here rather than relying only on extension enumeration.
    static func update(state: ProxyActivityState) {
        for activity in Activity<ProxyActivityAttributes>.activities where activity.activityState == .active || activity.activityState == .stale {
            // A late statistics response must not undo a close-button action.
            guard activity.content.state.phase != .stopping || activity.activityState == .stale else { continue }
            let publisher = publishers[activity.id] ?? ProxyActivityPublisher(update: ProxyActivityUpdates.update, remove: ProxyActivityUpdates.end)
            publishers[activity.id] = publisher
            publisher.publish(activity.id, state: state)
        }
    }

    static func start(state: ProxyActivityState) throws -> String? {
        guard UIApplication.shared.applicationState == .active else {
            HakoDiagnosticStore.shared.breadcrumb("全局代理实时活动等待应用回到前台")
            throw ProxyFailure("锁屏卡片等待创建，请回到 Hako 前台。代理连接仍可正常使用。")
        }
        if let existing = Activity<ProxyActivityAttributes>.activities.first(where: { $0.activityState == .active || $0.activityState == .stale }) {
            return existing.id
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            HakoDiagnosticStore.shared.breadcrumb("全局代理实时活动未获系统授权")
            throw ProxyFailure("锁屏状态卡片未开启，请在系统设置中允许 Hako 使用实时活动。代理连接仍可正常使用。")
        }
        do {
            let activity = try Activity.request(attributes: ProxyActivityAttributes(startedAt: .now),
                content: ActivityContent(state: state, staleDate: .now.addingTimeInterval(75)), pushType: nil)
            HakoDiagnosticStore.shared.breadcrumb("全局代理实时活动创建请求成功", detail: "ActivityKit 状态：\(activity.activityState)")
            return activity.id
        } catch {
            let failure = error as NSError
            HakoDiagnosticStore.shared.breadcrumb("全局代理实时活动创建失败", detail: "\(failure.domain) / \(failure.code)")
            throw ProxyFailure("无法创建锁屏卡片：\(error.localizedDescription)（\(failure.domain) / \(failure.code)）")
        }
    }

    static func endExisting() {
        // Capture IDs before yielding so this cleanup cannot end a later attempt.
        let ids = Activity<ProxyActivityAttributes>.activities.map(\.id)
        Task { for id in ids { await finish(id) } }
    }

    static func finishExisting() async {
        let ids = Activity<ProxyActivityAttributes>.activities.map(\.id)
        for id in ids { await finish(id) }
    }

    private static func finish(_ id: String) async {
        if let publisher = publishers.removeValue(forKey: id) {
            await withCheckedContinuation { continuation in publisher.end(id) { continuation.resume() } }
        } else { await ProxyActivityUpdates.end(id) }
    }
}
