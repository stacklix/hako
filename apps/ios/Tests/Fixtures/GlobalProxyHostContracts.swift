import Foundation
import Combine

@MainActor final class LocalNetworkService {
    static let shared = LocalNetworkService()
    var isLocal = false
    let changes = PassthroughSubject<Void, Never>()
    func refresh() async { }
}
enum AppNetworkConfigurationStore {
    struct Configuration { var ssids: [String] = [] }
    static func load(defaults: UserDefaults) -> Configuration { Configuration() }
}

// SettingsSheet records host breadcrumbs; protocol/UI tests do not exercise logging.
final class HakoDiagnosticStore {
    static let shared = HakoDiagnosticStore()
    func breadcrumb(_ text: String, detail: String = "") { }
}
