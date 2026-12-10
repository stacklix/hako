import ActivityKit
import Foundation

enum ProxyActivityUpdates {
    static func update(_ id: String, state: ProxyActivityState) async {
        guard let activity = Activity<ProxyActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.update(ActivityContent(state: state, staleDate: .now.addingTimeInterval(75)))
    }

    static func end(_ id: String) async {
        guard let activity = Activity<ProxyActivityAttributes>.activities.first(where: { $0.id == id }) else { return }
        await activity.end(nil, dismissalPolicy: .immediate)
    }
}
