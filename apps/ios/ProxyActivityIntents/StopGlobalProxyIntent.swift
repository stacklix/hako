import ActivityKit
import AppIntents
import NetworkExtension
import OSLog

// LiveActivityIntent executes in the containing app, even when the button is
// rendered by WidgetKit. It does not bring the app to the foreground.
struct StopGlobalProxyIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "关闭全局代理"
    static var openAppWhenRun = false
    static var isDiscoverable = false
    private static let log = Logger(subsystem: ProxyActivityAttributes.providerID, category: "LiveActivityStop")

    @MainActor func perform() async throws -> some IntentResult {
        let activities = Activity<ProxyActivityAttributes>.activities.filter { $0.activityState == .active || $0.activityState == .stale }
        Self.log.info("Proxy stop intent entered; extension process: \(Bundle.main.bundleURL.pathExtension == "appex")")
        for activity in activities {
            var state = activity.content.state; state.phase = .stopping
            await ProxyActivityUpdates.update(activity.id, state: state)
        }
        do {
            guard Bundle.main.bundleURL.pathExtension != "appex" else { throw ProxyActivityStopError.wrongProcess }
            let managers = try await NETunnelProviderManager.loadAllFromPreferences().filter {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == ProxyActivityAttributes.providerID
            }
            guard !managers.isEmpty else { throw ProxyActivityStopError.missingProfile }
            for manager in managers { try await manager.loadFromPreferences() }
            let connections = managers.filter {
                ($0.protocolConfiguration as? NETunnelProviderProtocol)?.providerBundleIdentifier == ProxyActivityAttributes.providerID
            }.map(\.connection)
            guard !connections.isEmpty else { throw ProxyActivityStopError.missingProfile }
            // Always send the stop request. A newly loaded manager's initial
            // cached status must not turn this into a card-only dismissal.
            for connection in connections { connection.stopVPNTunnel() }
            Self.log.info("Proxy stop request sent; matching connections: \(connections.count)")
            // End only on a confirmed disconnect. Invalid/unknown status or
            // preference failures retain the card and expose a retryable error.
            for _ in 0..<25 {
                if connections.allSatisfy({ $0.status == .disconnected }) {
                    for activity in activities { await ProxyActivityUpdates.end(activity.id) }
                    Self.log.info("Proxy disconnect confirmed")
                    return .result()
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw ProxyActivityStopError.unconfirmed
        } catch {
            let failure = error as NSError
            Self.log.error("Proxy disconnect not confirmed: \(failure.domain, privacy: .public) / \(failure.code)")
            for activity in activities {
                var state = activity.content.state; state.phase = .stopUnconfirmed
                await ProxyActivityUpdates.update(activity.id, state: state)
            }
            throw error
        }
    }
}

enum ProxyActivityStopError: Error, CustomLocalizedStringResourceConvertible {
    case unconfirmed, wrongProcess, missingProfile
    var localizedStringResource: LocalizedStringResource {
        switch self {
        case .unconfirmed: "尚未确认代理已关闭，请在 Hako 中检查连接状态。"
        case .wrongProcess: "关闭动作未在主应用中执行，请在 Hako 中关闭代理。"
        case .missingProfile: "未找到 Hako 代理配置，请在 Hako 中检查连接状态。"
        }
    }
}
