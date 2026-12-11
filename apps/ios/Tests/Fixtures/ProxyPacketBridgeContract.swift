import Foundation
import NetworkExtension

// The already-shipped C/HEV bridge is linked by the app build. Keep its contract
// separate so the provider and native protocol layer also typecheck without SPM.
final class ProxyPacketBridge {
    var bytes: ProxyByteCount { ProxyByteCount() }
    init(flow: NEPacketTunnelFlow, configuration: String, callbackQueue: DispatchQueue) throws { }
    func start(completion: @escaping (Error?) -> Void, onFailure: @escaping (Error) -> Void) { }
    func send(_ packets: [Data], protocols: [NSNumber]) { }
    func pause() { }
    func stop(completion: @escaping (Result<Void, Error>) -> Void) { }
}
