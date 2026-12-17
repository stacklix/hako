// Asset archives require both an eligible local binding and a fresh remote check.
struct CryptoGitHubRepository: GitHubRepositoryAccess {
    let base: any GitHubRemoteRepository

    var isConfigured: Bool {
        guard base.isConfigured, let option = base.configuredOption else { return false }
        return GitHubSelection.crypto.accepts(option)
    }

    var storageScope: String { "private|" + base.storageScope }

    private func verify() async throws {
        guard isConfigured else {
            throw HakoError(message: "请在加密资产设置中选择私有仓库。")
        }
        guard try await base.remoteIsPrivate() else {
            throw HakoError(message: "GitHub 上的资产仓库不是私有仓库，已停止同步。请在加密资产设置中重新选择。")
        }
    }

    func listFiles(in directory: String) async throws -> GitHubDirectorySnapshot {
        try await verify()
        return try await base.listFiles(in: directory)
    }

    func readFile(at path: String, revision: String?) async throws -> GitHubFileSnapshot {
        try await verify()
        return try await base.readFile(at: path, revision: revision)
    }

    func commit(files: [String: String], expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult {
        try await verify()
        return try await base.commit(files: files, expectedHead: expectedHead, message: message)
    }
}
