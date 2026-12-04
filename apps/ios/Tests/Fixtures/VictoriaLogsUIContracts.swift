import Foundation
import SwiftUI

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
