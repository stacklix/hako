import Foundation

// App-level share-extension synchronization is outside this feature's type check.
enum HakoShareBridge {
    static func publishModel(_ profiles: LanguageModelProfiles) throws { }
}

// Host boundaries only; all VictoriaLogs models, transport, stores and views are real.
enum AppServices {
    static func frpHTTP() -> (any FRPHTTPAccess)? { nil }
}
@MainActor final class LocalNetworkService {
    static let shared = LocalNetworkService()
    var isLocal = false
    func refresh() async { }
}
@MainActor final class HakoDiagnosticStore {
    static let shared = HakoDiagnosticStore()
    func breadcrumb(_ message: String, detail: String = "") { }
}
