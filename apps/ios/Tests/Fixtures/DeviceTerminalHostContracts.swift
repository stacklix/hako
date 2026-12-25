// Isolate host networking and terminal rendering; connection models, transport,
// persistence, synchronization, forms and connection/session views are production code.
import SwiftUI
import Combine
import Foundation

enum HakoLogSource { case devices, hako }
@MainActor enum ConsoleClient {
    static var shared: any AuthenticatedServerAccess { fatalError("No host network in typecheck fixture") }
}
@MainActor final class DeviceManagementClient: ObservableObject {
    static let shared = DeviceManagementClient()
    var requestContext = "fixture-context"
    var isPairedMode = false
    func openTerminal(agentID: String) async throws -> (DeviceTerminalChannel, Data) { throw URLError(.unsupportedURL) }
}
struct DeviceTerminalChannel {
    let socket: URLSessionWebSocketTask
    func send(_ value: URLSessionWebSocketTask.Message) async throws { throw URLError(.unsupportedURL) }
    func receive() async throws -> URLSessionWebSocketTask.Message { throw URLError(.unsupportedURL) }
}
struct ConsoleAgent { let id: String; let name: String; let online: Bool }
@MainActor protocol HakoNativeTerminalData: ObservableObject {
    var connected: Bool { get }
    var display: HakoTerminalDisplay { get }
    func send(_ bytes: Data)
    func resize(columns: Int, rows: Int)
}
struct HakoNativeTerminal<Session: HakoNativeTerminalData>: View {
    @ObservedObject var data: Session
    let active: Bool
    let logSource: HakoLogSource
    var allowMouseReporting = true
    var body: some View { EmptyView() }
}
struct HakoClipboardCopyButton: View {
    let text: String
    let source: String
    var sensitive = false
    var body: some View { EmptyView() }
}
@MainActor final class HakoDiagnosticStore {
    static let shared = HakoDiagnosticStore()
    func breadcrumb(_ message: String, detail: String = "") {}
}
