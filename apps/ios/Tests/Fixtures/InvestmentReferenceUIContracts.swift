// Host services are isolated; all investment-reference production views and data code are real.
import Combine
import Foundation
import SwiftUI

enum HakoLogSource { case investmentReference, hako }
enum HakoLogLevel { case info, warning, error }
enum HakoLog { static func record(_ source: HakoLogSource, _ level: HakoLogLevel, _ message: String, detail: String = "") {} }
enum HakoTokens {
    static func readGroup(containing key: String) throws -> [String: String] { [:] }
    static func read(_ key: String) throws -> String { "fixture" } }
enum HakoTokenVault { static let didSave = Notification.Name("reference-fixture-credentials") }
enum MarketAPIRequestContext { @TaskLocal static var reason: String? }
enum HTTPTransport {
    static func makeSession(requestTimeout: TimeInterval, delegate: URLSessionDelegate? = nil) -> URLSession {
        URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
    }
    static func data(for request: URLRequest, source: HakoLogSource, secrets: [String], logBody: Bool) async throws -> (Data, URLResponse) { throw URLError(.unsupportedURL) }
    static func isTaskCancellation(_ error: Error) -> Bool { error is CancellationError || Task.isCancelled }
}
@MainActor protocol AuthenticatedServerAccess: AnyObject {
    var serverURL: String { get }
    var username: String { get }
    var changes: AnyPublisher<Void, Never> { get }
    var requestContext: String { get }
    var authenticated: Bool { get }
    func send(_ path: String, method: String, body: [String: Any]?, logSource: HakoLogSource) async throws -> Data
}
struct HakoError: LocalizedError { let message: String; var errorDescription: String? { message } }
struct ServerHTTPError: Error { let status: Int; let code: String }
@MainActor enum RemoteNotificationRegistration { static func prepare() async throws {} }
@MainActor final class ReferenceAuthenticationFixture: AuthenticatedServerAccess {
    var serverURL = ""
    var username = ""
    var requestContext: String { serverURL + username }
    var authenticated = true
    var changes: AnyPublisher<Void, Never> { Empty().eraseToAnyPublisher() }
    func send(_ path: String, method: String, body: [String: Any]?, logSource: HakoLogSource) async throws -> Data { throw URLError(.unsupportedURL) }
}
@MainActor enum AuthenticatedServerService { static let shared = ReferenceAuthenticationFixture() }
extension String { var consoleDigest: String { self } }
struct HakoCredentialStatus: View { let key: String; var body: some View { Text(key) } }
struct HakoTokensView: View { var body: some View { EmptyView() } }
@MainActor final class HakoDiagnosticStore {
    static let shared = HakoDiagnosticStore()
    func breadcrumb(_ message: String, detail: String = "") {}
}

enum LongbridgeEndpoint { static let mainland = URL(string: "https://quotes.invalid") }
enum HakoShareBridge { static func publishModel(_ profiles: LanguageModelProfiles) throws {} }
struct LanguageModelSelectionSheet: View { let scope: LanguageModelScope; var body: some View { EmptyView() } }
enum HakoClipboard { static func copy(_ text: String) {} }
