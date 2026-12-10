// Host services are isolated; all investment-reference production views and data code are real.
import Combine
import Foundation
import SwiftUI

enum HakoLogSource { case investmentReference }
enum HakoTokens { static func read(_ key: String) throws -> String { "fixture" } }
enum HakoTokenVault { static let didSave = Notification.Name("reference-fixture-credentials") }
enum MarketAPIRequestContext { @TaskLocal static var reason: String? }
enum HTTPTransport {
    static func data(for request: URLRequest, source: HakoLogSource, secrets: [String], logBody: Bool) async throws -> (Data, URLResponse) { throw URLError(.unsupportedURL) }
    static func isTaskCancellation(_ error: Error) -> Bool { error is CancellationError || Task.isCancelled }
}
@MainActor final class ReferenceAuthenticationFixture {
    var serverURL = ""
    var username = ""
    var changes: AnyPublisher<Void, Never> { Empty().eraseToAnyPublisher() }
}
@MainActor enum AuthenticatedServerService { static let shared = ReferenceAuthenticationFixture() }
extension String { var consoleDigest: String { self } }
struct HakoCredentialStatus: View { let key: String; var body: some View { Text(key) } }
struct HakoTokensView: View { var body: some View { EmptyView() } }
@MainActor final class HakoDiagnosticStore {
    static let shared = HakoDiagnosticStore()
    func breadcrumb(_ message: String, detail: String = "") {}
}
