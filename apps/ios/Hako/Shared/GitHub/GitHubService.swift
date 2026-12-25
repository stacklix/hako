import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct GitHubService: GitHubRemoteRepository {
    let configuredOption: GitHubRepositoryOption?
    private let settings: GitHubSettings
    private let tokenProvider: () throws -> String
    private let session: URLSession
    private let apiRoot: URL?
    private static let bundledRoot: URL? = {
        struct Endpoint: Decodable { let root: URL }
        guard let file = Bundle.main.url(forResource: "github-api", withExtension: "json"),
              let data = try? Data(contentsOf: file),
              let url = try? JSONDecoder().decode(Endpoint.self, from: data).root,
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil,
              url.query == nil, url.fragment == nil else { return nil }
        return url
    }()

    init(settings: GitHubSettings, tokenProvider: @escaping () throws -> String, session: URLSession = HTTPTransport.shared,
         configuredOption: GitHubRepositoryOption? = nil, apiRoot: URL? = Self.bundledRoot) {
        self.apiRoot = apiRoot
        self.configuredOption = configuredOption
        self.settings = settings; self.tokenProvider = tokenProvider; self.session = session
    }

    var isConfigured: Bool { !settings.repositoryURL.isEmpty }
    var storageScope: String { settings.storageScope }

    func remoteIsPrivate() async throws -> Bool {
        try settings.validate()
        let repo = try settings.repository()
        struct Check: Decodable {
            struct Repository: Decodable {
                struct Branch: Decodable { let name: String }
                let isPrivate: Bool
                let ref: Branch?
            }
            let repository: Repository?
        }
        let response = try await graphql("""
            query HakoRepository($owner: String!, $name: String!, $ref: String!) {
              repository(owner: $owner, name: $name) { isPrivate ref(qualifiedName: $ref) { name } }
            }
            """, variables: ["owner": repo.owner, "name": repo.name, "ref": "refs/heads/" + settings.branch], as: Check.self)
        if let errors = response.errors, !errors.isEmpty { throw failure(errors) }
        guard let result = response.data?.repository, result.ref != nil else {
            throw HakoError(message: "找不到仓库或分支，请检查地址和访问权限。")
        }
        return result.isPrivate
    }

    func checkConnection(isPrivate: Bool) async throws {
        let actual = try await remoteIsPrivate()
        guard actual == isPrivate else {
            throw HakoError(message: actual ? "此仓库为私有，请打开私有仓库开关。" : "此仓库并非私有，请检查仓库可见性。")
        }
    }

    private struct APIError: Decodable { let message: String; let type: String?; let path: [String]? }
    private struct Envelope<T: Decodable>: Decodable { let data: T?; let errors: [APIError]? }
    private struct SnapshotData: Decodable {
        struct Repository: Decodable {
            struct Ref: Decodable { let target: Commit? }
            let ref: Ref?
            let object: Commit?
        }
        let repository: Repository?
    }
    private struct Commit: Decodable {
        struct File: Decodable {
            struct Object: Decodable {
                struct Entry: Decodable { let name: String; let type: String; let mode: Int }
                let text: String?
                let isBinary: Bool?
                let isTruncated: Bool?
                let entries: [Entry]?
            }
            let object: Object?
        }
        struct History: Decodable {
            struct Node: Decodable { let committedDate: String }
            let nodes: [Node]
        }
        let oid: String
        let tree: File.Object?
        let file: File?
        let history: History?
    }
    private struct MutationData: Decodable {
        struct Result: Decodable {
            struct Commit: Decodable {
                struct Signature: Decodable { let isValid: Bool; let wasSignedByGitHub: Bool }
                let oid: String
                let signature: Signature?
            }
            let commit: Commit?
        }
        let createCommitOnBranch: Result?
    }

    private static let rootQuery = """
    query HakoRoot($owner: String!, $name: String!, $ref: String!) {
      repository(owner: $owner, name: $name) {
        ref(qualifiedName: $ref) { target { ... on Commit {
          oid
          tree { entries { name type mode } }
        } } }
      }
    }
    """
    private static let directoryQuery = """
    query HakoDirectory($owner: String!, $name: String!, $ref: String!, $path: String!) {
      repository(owner: $owner, name: $name) {
        ref(qualifiedName: $ref) { target { ... on Commit {
          oid
          file(path: $path) { object { ... on Tree { entries { name type mode } } } }
        } } }
      }
    }
    """
    private static let snapshotQuery = """
    query HakoSnapshot($owner: String!, $name: String!, $ref: String!, $path: String!) {
      repository(owner: $owner, name: $name) {
        ref(qualifiedName: $ref) { target { ... on Commit {
          oid
          file(path: $path) { object { ... on Blob { text isBinary isTruncated } } }
          history(first: 1, path: $path) { nodes { committedDate } }
        } } }
      }
    }
    """
    private static let pinnedQuery = """
    query HakoFile($owner: String!, $name: String!, $oid: GitObjectID!, $path: String!) {
      repository(owner: $owner, name: $name) {
        object(oid: $oid) { ... on Commit {
          oid
          file(path: $path) { object { ... on Blob { text isBinary isTruncated } } }
          history(first: 1, path: $path) { nodes { committedDate } }
        } }
      }
    }
    """
    private static let commitMutation = """
    mutation HakoCommit($input: CreateCommitOnBranchInput!) {
      createCommitOnBranch(input: $input) {
        commit { oid signature { isValid wasSignedByGitHub } }
      }
    }
    """

    private func validate(path: String) throws {
        try settings.validate()
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.contains("\\"), parts.allSatisfy({ !$0.isEmpty && $0 != "." && $0 != ".." }),
              !path.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw HakoError(message: "GitHub 文件路径无效。")
        }
    }
    private func variables(path: String) throws -> [String: Any] {
        try validate(path: path)
        let repository = try settings.repository()
        return ["owner": repository.owner, "name": repository.name, "ref": "refs/heads/" + settings.branch, "path": path]
    }
    private func failure(_ errors: [APIError]) -> HakoError {
        HakoError(message: "GitHub 请求失败：" + errors.map(\.message).joined(separator: "；"))
    }
    private func graphql<T: Decodable>(_ query: String, variables: [String: Any], as: T.Type) async throws -> Envelope<T> {
        let token = try tokenProvider()
        guard !token.isEmpty else { throw HakoError(message: "请先在主应用设置中保存 GitHub Token。") }
        guard let apiRoot else { throw HakoError(message: "缺少 GitHub API 配置。") }
        var request = URLRequest(url: apiRoot.appendingPathComponent("graphql"), cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 45)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["query": query, "variables": variables])
        let (data, response) = try await HTTPTransport.data(for: request, using: session, secrets: [token], logBody: false)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw HakoError(message: "GitHub 请求失败（HTTP \(status)），请检查网络及主应用的仓库访问权限。") }
        return try JSONDecoder().decode(Envelope<T>.self, from: data)
    }

    func listFiles(in directory: String) async throws -> GitHubDirectorySnapshot {
        let root = directory == "/"
        let parameters: [String: Any]
        if root {
            try settings.validate()
            let repo = try settings.repository()
            parameters = ["owner": repo.owner, "name": repo.name, "ref": "refs/heads/" + settings.branch]
        } else {
            parameters = try variables(path: directory)
        }
        let response = try await graphql(root ? Self.rootQuery : Self.directoryQuery, variables: parameters, as: SnapshotData.self)
        if let errors = response.errors, !errors.isEmpty {
            // A new directory has no tree until the first commit. Never ignore repository or branch errors.
            guard !root, response.data?.repository?.ref?.target?.file == nil,
                  errors.allSatisfy({ $0.type == "NOT_FOUND" && $0.path == ["repository", "ref", "target", "file"] })
            else { throw failure(errors) }
        }
        guard let head = response.data?.repository?.ref?.target, !head.oid.isEmpty else {
            throw HakoError(message: "找不到 GitHub 仓库或分支，请检查主应用配置。")
        }
        let listing = root ? head.tree?.entries : head.file?.object?.entries
        if listing == nil && (root || head.file != nil) { throw HakoError(message: "GitHub 指定路径不是可读取的目录。") }
        let entries = (listing ?? []).map { GitHubDirectorySnapshot.Entry(name: $0.name, kind: $0.mode == 0o120000 ? "symlink" : $0.type) }
        return GitHubDirectorySnapshot(head: head.oid, entries: entries)
    }

    func readFile(at path: String, revision: String?) async throws -> GitHubFileSnapshot {
        var vars = try variables(path: path)
        let response: Envelope<SnapshotData>
        if let revision {
            guard !revision.isEmpty else { throw HakoError(message: "GitHub 快照标识无效。") }
            vars["ref"] = nil; vars["oid"] = revision
            response = try await graphql(Self.pinnedQuery, variables: vars, as: SnapshotData.self)
        } else { response = try await graphql(Self.snapshotQuery, variables: vars, as: SnapshotData.self) }
        if let errors = response.errors, !errors.isEmpty { throw failure(errors) }
        guard let commit = revision == nil ? response.data?.repository?.ref?.target : response.data?.repository?.object,
              !commit.oid.isEmpty else { throw HakoError(message: "无法读取 GitHub 仓库快照。") }
        if let revision, commit.oid != revision { throw HakoError(message: "GitHub 返回的快照与请求不一致。") }
        var text: String?
        if let file = commit.file {
            guard let object = file.object, object.isBinary == false, object.isTruncated == false, let value = object.text else {
                throw HakoError(message: "GitHub 文件不是完整的可读取文本，已停止处理。")
            }
            text = value
        }
        var modified: Date?
        if let timestamp = commit.history?.nodes.first?.committedDate {
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            guard let date = ISO8601DateFormatter().date(from: timestamp) ?? fractional.date(from: timestamp) else {
                throw HakoError(message: "GitHub 文件提交时间无效。")
            }
            modified = date
        }
        return GitHubFileSnapshot(head: commit.oid, text: text, lastCommitAt: modified)
    }

    func readData(at path: String, revision: String) async throws -> Data {
        try validate(path: path)
        guard let apiRoot, !revision.isEmpty else { throw HakoError(message: "缺少 GitHub API 配置或快照标识。") }
        let repo = try settings.repository()
        let url = apiRoot.appendingPathComponent("repos/\(repo.owner)/\(repo.name)/contents/" + path)
            .appending(queryItems: [URLQueryItem(name: "ref", value: revision)])
        let token = try tokenProvider()
        guard !token.isEmpty else { throw HakoError(message: "请先在主应用设置中保存 GitHub Token。") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 60)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/vnd.github.raw+json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await HTTPTransport.data(for: request, using: session, secrets: [token], logBody: false)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw HakoError(message: "GitHub 文件下载失败（HTTP \(status)）。") }
        return bytes
    }

    func commit(files: [String: String], expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult {
        try await commit(data: files.mapValues { Data($0.utf8) }, deleting: [], expectedHead: expectedHead, message: message)
    }

    func commit(data files: [String: Data], deleting: Set<String>, expectedHead: String, message: GitHubCommitMessage) async throws -> GitHubCommitResult {
        guard !files.isEmpty || !deleting.isEmpty else { return .unchanged }
        guard deleting.isDisjoint(with: files.keys) else { throw HakoError(message: "GitHub 提交路径重复。") }
        try files.keys.forEach { try validate(path: $0) }
        try deleting.forEach { try validate(path: $0) }
        guard !expectedHead.isEmpty else { throw HakoError(message: "GitHub 提交缺少快照标识。") }
        let repository = try settings.repository()
        var description = ["headline": message.headline]
        if let body = message.body { description["body"] = body }
        let additions = files.keys.sorted().map { ["path": $0, "contents": files[$0]!.base64EncodedString()] }
        var changes = ["additions": additions]
        if !deleting.isEmpty { changes["deletions"] = deleting.sorted().map { ["path": $0] } }
        let input: [String: Any] = [
            "branch": ["repositoryNameWithOwner": "\(repository.owner)/\(repository.name)", "branchName": settings.branch],
            "expectedHeadOid": expectedHead, "message": description, "fileChanges": changes
        ]
        let response = try await graphql(Self.commitMutation, variables: ["input": input], as: MutationData.self)
        if let errors = response.errors, !errors.isEmpty {
            if errors.allSatisfy({ $0.type == "STALE_DATA" }) { return .staleHead }
            throw failure(errors)
        }
        guard let commit = response.data?.createCommitOnBranch?.commit, !commit.oid.isEmpty else {
            throw HakoError(message: "GitHub 未确认提交结果。")
        }
        guard commit.signature?.isValid == true, commit.signature?.wasSignedByGitHub == true else {
            throw HakoError(message: "数据已提交，但 GitHub 签名状态尚未确认，请检查提交 \(commit.oid)。")
        }
        return .committed(commit.oid)
    }
}
