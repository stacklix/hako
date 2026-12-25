import Foundation

struct GitHubRepositoryOption: Identifiable, Equatable, Sendable {
    let id: String
    let fullName: String
    let branch: String
    let isPrivate: Bool
    var label: String { fullName + " · " + branch }
}

// Only identity is registered with the host.
final class GitHubTarget: Hashable, Sendable {
    let key: String
    let title: String

    init(key: String, title: String) {
        self.key = key
        self.title = title
    }

    static func == (lhs: GitHubTarget, rhs: GitHubTarget) -> Bool { lhs === rhs }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }
}

// Child-owned picker configuration. The host never receives the selection rule.
struct GitHubSelection: Sendable {
    let target: GitHubTarget
    var emptyMessage = "请先在主应用的 GitHub 配置中添加仓库。"
    var notice: String? = nil
    let selectableRepositories: @Sendable ([GitHubRepositoryOption]) -> [GitHubRepositoryOption]

    func accepts(_ repository: GitHubRepositoryOption) -> Bool {
        selectableRepositories([repository]).contains(repository)
    }
}

// Host capability contract. No credentials, transport DTOs or child feature types.
protocol GitHubRepositoryAccess {
    var isConfigured: Bool { get }
    var storageScope: String { get }
    func listFiles(in directory: String) async throws -> GitHubDirectorySnapshot
    func readFile(at path: String, revision: String?) async throws -> GitHubFileSnapshot
    func commit(files: [String: String], expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult
}

protocol GitHubRemoteRepository: GitHubRepositoryAccess {
    var configuredOption: GitHubRepositoryOption? { get }
    func remoteIsPrivate() async throws -> Bool
    func readData(at path: String, revision: String) async throws -> Data
    func commit(data: [String: Data], deleting: Set<String>, expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult
}

extension GitHubRepositoryAccess {
    var isConfigured: Bool { true }
}

struct GitHubDirectorySnapshot {
    struct Entry { let name: String; let kind: String }
    let head: String
    let entries: [Entry]
}

struct GitHubFileSnapshot {
    let head: String
    let text: String?
    // Includes the last deletion commit even when the file no longer exists.
    let lastCommitAt: Date?
}

struct GitHubCommitMessage {
    let headline: String
    var body: String? = nil
}

enum GitHubCommitResult: Equatable {
    case committed(String)
    case unchanged
    case staleHead
}
