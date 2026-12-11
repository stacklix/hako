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

    // Connection values are local snapshots, not a background health signal.
    func title(stale: Bool) -> String {
        switch phase {
        case .stopping: stale ? "关闭未确认" : phase.title
        case .stopUnconfirmed: phase.title
        default: "最近确认：" + phase.title
        }
    }
    func staleDate(at date: Date = .now) -> Date? {
        phase == .stopping ? date.addingTimeInterval(15) : nil
    }
    var canStop: Bool { phase != .stopping }
}

// macOS exposes the module, but ActivityAttributes is only available on iOS.
#if os(iOS) && canImport(ActivityKit)
import ActivityKit

struct ProxyActivityAttributes: ActivityAttributes {
    typealias ContentState = ProxyActivityState
    static let providerID = "me.stackli.hako.PacketTunnel"
    var startedAt: Date
}
#endif
