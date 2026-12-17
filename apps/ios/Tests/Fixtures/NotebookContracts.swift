import Combine
import Foundation

@MainActor enum AuthenticatedServerService {
    static let shared = Account()
    struct Account {
        let username = "example"
        let serverURL = ""
        let changes = PassthroughSubject<Void, Never>()
    }
}

@MainActor enum AppServices {
    static func gitHub(for target: GitHubTarget, slot: UUID? = nil) -> any GitHubRemoteRepository { fatalError("typecheck only") }
}

enum HakoShareBridge {
    static func publishModel(_ profiles: LanguageModelProfiles) throws {}
}
