import Foundation

// Compile-only host contracts; model persistence, the share bridge and Keychain
// remain the real implementations in the native iOS sharing check.
@MainActor
final class ConsoleClient {
    static let shared = ConsoleClient()
    let authenticated = false
    let logoutPending = false
    let serverURL = ""
    let username = ""
}

@MainActor
enum HakoApplications {
    static func sharingRoutes() -> [HakoShareRoute] { [] }
    static func processShareReceipts() async { }
}

extension String {
    var consoleDigest: String { self }
}
