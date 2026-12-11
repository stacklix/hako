import ActivityKit
import Foundation
import OSLog

enum ProxyActivityUpdates {
    private static let log = Logger(subsystem: "me.stackli.hako", category: "ProxyLiveActivity")

    static func update(_ id: String, state: ProxyActivityState) async {
        let activities = Activity<ProxyActivityAttributes>.activities
        guard let activity = activities.first(where: { $0.id == id }) else {
            log.error("Activity update skipped: no matching activity; process=\(Bundle.main.bundleIdentifier ?? "unknown", privacy: .public), visible=\(activities.count)")
            return
        }
        log.info("Activity update started: process=\(Bundle.main.bundleIdentifier ?? "unknown", privacy: .public), phase=\(state.phase.rawValue, privacy: .public)")
        await activity.update(ActivityContent(state: state, staleDate: state.staleDate()))
        log.info("Activity update completed: process=\(Bundle.main.bundleIdentifier ?? "unknown", privacy: .public)")
    }

    static func end(_ id: String) async {
        guard let activity = Activity<ProxyActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
    }
}
