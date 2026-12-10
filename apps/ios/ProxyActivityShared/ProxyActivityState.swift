import Foundation

struct ProxyActivityState: Codable, Hashable {
    enum Phase: String, Codable {
        case connecting, connected, waiting, stopping, stopUnconfirmed
        var title: String {
            switch self {
            case .connecting: "正在连接"
            case .connected: "已连接"
            case .waiting: "等待网络"
            case .stopping: "正在关闭"
            case .stopUnconfirmed: "关闭未确认"
            }
        }
    }
    var phase: Phase
    var client: String
    var address: String
    var scope: String
    var protocolName: String

    // A stale card must never claim that forwarding is still working.
    func title(stale: Bool) -> String { stale ? "状态待确认" : phase.title }
    var canStop: Bool { phase != .stopping }
}

// macOS exposes the module, but ActivityAttributes is only available on iOS.
#if os(iOS) && canImport(ActivityKit)
import ActivityKit

struct ProxyActivityAttributes: ActivityAttributes {
    typealias ContentState = ProxyActivityState
    static let providerID = "me.stackli.hako.PacketTunnel"
    static let startOption = "hako.proxy.liveActivity"
    var startedAt: Date
}
#endif
