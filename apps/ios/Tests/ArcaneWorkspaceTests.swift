import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class WorkspaceMockProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (Int, Data))?
    static func respond(_ block: @escaping (URLRequest) throws -> (Int, Data)) {
        lock.lock(); defer { lock.unlock() }; handler = block
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            Self.lock.lock()
            let result: Result<(Int, Data), Error>
            do { result = .success(try Self.handler!(request)) } catch { result = .failure(error) }
            Self.lock.unlock()
            let (status, data) = try result.get()
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { }
}

@main struct ArcaneWorkspaceTests {
    static func main() async throws {
        func bytes(_ text: String) -> Data { Data(text.utf8) }
        let decoder = JSONDecoder()
        let projectJSON = #"{"id":"p1","name":"app","path":"/projects/app","composeFileName":"compose.yaml","composeContent":"services: {}\n","envContent":"OLD=1\n"}"#
        let project = try decoder.decode(ArcaneProjectDocument.self, from: bytes(projectJSON))
        precondition(project.configurationFiles.map(\.relativePath) == ["compose.yaml", ".env"])
        precondition(project.editable(.compose) && project.content(.env) == "OLD=1\n")
        let git = try decoder.decode(ArcaneProjectDocument.self, from: bytes(#"{"id":"p1","name":"app","gitOpsManagedBy":"sync1"}"#))
        precondition(!git.editable(.compose) && git.editable(.env), "Git source files are read-only; effective env saves use Arcane's override handling")
        let archived = try decoder.decode(ArcaneProjectDocument.self, from: bytes(#"{"id":"p1","name":"app","isArchived":true}"#))
        precondition(!archived.editable(.compose) && !archived.editable(.env))
        let binary = try decoder.decode(ArcaneWorkspaceContent.self, from: bytes(#"{"relativePath":"logo.png","mimeType":"image/png","size":20,"editable":false,"readOnlyReason":"binary"}"#))
        precondition(!binary.viewable && binary.reasonText != nil)
        let readonly = try decoder.decode(ArcaneWorkspaceContent.self, from: bytes(#"{"relativePath":"config.txt","content":"source","mimeType":"text/plain","size":6,"editable":false,"readOnlyReason":"gitops_managed"}"#))
        precondition(readonly.viewable && !readonly.editable)
        for invalid in ["", "/etc/passwd", "../secret", "config/../secret", "a//b", "./.env", "a\\b", "bad\nname"] {
            do { try ArcaneWorkspacePath.validate(invalid); fatalError("Invalid workspace path accepted") }
            catch is ArcaneFailure { }
        }
        let path = "配置/conf #1.env"
        try ArcaneWorkspacePath.validate(path)
        precondition(ArcaneWorkspacePath.parent(path) == "配置" && ArcaneWorkspacePath.parent(".env") == "")
        let summaries = [ArcaneProjectSummary(id: "p1", name: "app", path: "/projects/a"),
                         ArcaneProjectSummary(id: "p2", name: "app", path: "/projects/b")]
        let resolved = try ArcaneProjectSummary.resolve(summaries, name: "app", workingDir: "/projects/b/")
        precondition(resolved.id == "p2")
        do { _ = try ArcaneProjectSummary.resolve(summaries, name: "app", workingDir: nil); fatalError("Ambiguous project accepted") }
        catch is ArcaneFailure { }
        let patch = try JSONSerialization.jsonObject(with: JSONEncoder().encode(ArcaneProjectPatch(kind: .env, content: ""))) as! [String: Any]
        precondition(patch.count == 1 && patch["envContent"] as? String == "", "An empty env file is an explicit edit; unrelated fields stay omitted")

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WorkspaceMockProtocol.self]
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        let client = try ArcaneClient(connection: ArcaneConnection(name: "test", address: "https://arcane.example.com/proxy", apiKey: "test-key"), session: session)
        let treeJSON = #"{"files":[{"name":"config.txt","relativePath":"nested/config.txt","size":3,"isDirectory":false,"isSymlink":false,"editable":true}],"fileTreeRevision":"","fileTreeTruncated":false}"#
        func envelope(_ text: String) -> Data { bytes("{\"success\":true,\"data\":\(text)}") }
        func failure(status: Int? = nil, unknown: Bool? = nil, _ block: () async throws -> Void) async {
            do { try await block(); fatalError("Expected workspace request failure") }
            catch let error as ArcaneFailure {
                if let status { precondition(error.status == status) }
                if let unknown { precondition(error.outcomeUnknown == unknown) }
            } catch { fatalError("Unexpected error: \(error)") }
        }
        WorkspaceMockProtocol.respond { request in
            precondition(request.value(forHTTPHeaderField: "X-Api-Key") == "test-key")
            precondition(request.url!.path == "/proxy/api/agents/remote/projects")
            return (200, envelope(#"[{"id":"p1","name":"app","path":"/projects/app"}]"#))
        }
        let projects = try await client.projects("remote")
        precondition(projects.first?.id == "p1")
        WorkspaceMockProtocol.respond { request in
            precondition(request.url!.path.hasSuffix("/p1/workspace"))
            return (200, envelope(treeJSON))
        }
        let tree = try await client.workspace("remote", project: "p1")
        precondition(tree.files.first?.relativePath == "nested/config.txt")
        // Arcane 3.2 returns direct children only. Every navigation, including
        // a reload or returning to root, must request that folder explicitly.
        var listedFolders: [String] = []
        WorkspaceMockProtocol.respond { request in
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
            let folder = query.first(where: { $0.name == "path" })?.value ?? ""
            listedFolders.append(folder)
            precondition(request.httpMethod == "GET" && request.url!.path.hasSuffix("/p1/workspace"))
            let relative = folder.isEmpty ? "data" : folder == "data" ? "data/配置 #1" : folder + "/config.txt"
            let directory = folder.isEmpty || folder == "data"
            let response: [String: Any] = ["files": [["name": relative.split(separator: "/").last.map(String.init)!,
                "relativePath": relative, "size": 0, "isDirectory": directory, "isSymlink": false, "editable": true]],
                "fileTreeRevision": "", "fileTreeTruncated": false]
            return (200, try JSONSerialization.data(withJSONObject: ["success": true, "data": response]))
        }
        for folder in ["", "data", "data/配置 #1", "data/配置 #1", "data", ""] {
            let listing = try await client.workspace("remote", project: "p1", folder: folder)
            precondition(listing.folderPath == folder && listing.files.count == 1)
            precondition(ArcaneWorkspacePath.parent(listing.files[0].relativePath) == folder)
            if folder == "data/配置 #1" {
                let plan = try ArcaneWorkspaceMutation.createFile(parent: folder).plan(name: "new.txt", project: project, workspace: listing)
                precondition(plan.target == folder + "/new.txt", "A listed folder need not appear among its own children")
            }
        }
        precondition(listedFolders == ["", "data", "data/配置 #1", "data/配置 #1", "data", ""])
        await failure { _ = try await client.workspace("remote", project: "p1", folder: "../outside") }
        precondition(listedFolders.count == 6, "Reject traversal before sending a request")
        WorkspaceMockProtocol.respond { request in
            let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
            precondition(parts.queryItems == [URLQueryItem(name: "relativePath", value: path)])
            return (200, try JSONSerialization.data(withJSONObject: ["success": true, "data": ["relativePath": path, "content": "old\r\n", "mimeType": "text/plain", "size": 5, "editable": true]]))
        }
        let text = try await client.workspaceFile("remote", project: "p1", path: path)
        precondition(text.content == "old\r\n" && text.viewable)

        var writes = 0
        WorkspaceMockProtocol.respond { request in
            if request.httpMethod == "GET" { return (200, envelope(treeJSON)) }
            writes += 1
            precondition(request.httpMethod == "PATCH" && request.url!.path.hasSuffix("/p1/workspace"))
            let type = request.value(forHTTPHeaderField: "Content-Type")!
            let boundary = String(type.split(separator: "=").last!)
            let body = String(data: readBody(request), encoding: .utf8)!
            let parts = body.components(separatedBy: "--" + boundary).filter { $0.contains("Content-Disposition:") }
            precondition(parts.count == 3 && parts[0].contains("name=\"manifest\"") && parts[1].contains("name=\"files\""))
            let manifestText = parts[0].components(separatedBy: "\r\n\r\n")[1]
            precondition(manifestText.hasSuffix("\r\n"))
            // CRLF is one Swift Character, but the multipart terminator is two bytes.
            let manifestData = Data(manifestText.utf8.dropLast(2))
            let manifest = try JSONSerialization.jsonObject(with: manifestData) as! [String: Any]
            let changes = manifest["fileChanges"] as! [[String: Any]]
            precondition(manifest["fileTreeRevision"] == nil && manifest.count == 1)
            precondition(changes[0]["relativePath"] as? String == path && changes[0]["operation"] as? String == "update_file")
            precondition(changes[0]["uploadIndex"] as? Int == 0 && changes[0]["baselineIndex"] as? Int == 1)
            precondition(parts[1].hasSuffix("\r\n\r\nnew😀\n\r\n") && parts[2].hasSuffix("\r\n\r\nold\r\n\r\n"), "Both desired and exact baseline bytes must be uploaded")
            return (200, envelope(#"{"message":"Project workspace updated successfully"}"#))
        }
        let refreshedTree = try await client.saveWorkspaceFile("remote", project: "p1", path: path, baseline: "old\r\n", content: "new😀\n")
        precondition(writes == 1 && refreshedTree.files.first?.relativePath == "nested/config.txt")
        await failure { _ = try await client.saveWorkspaceFile("remote", project: "p1", path: "../secret", baseline: "", content: "new") }
        precondition(writes == 1)

        writes = 0
        WorkspaceMockProtocol.respond { request in
            if request.httpMethod == "GET" { return (200, envelope(projectJSON)) }
            writes += 1
            precondition(request.httpMethod == "PATCH" && request.url!.path.hasSuffix("/projects/p1"))
            let body = try JSONSerialization.jsonObject(with: readBody(request)) as! [String: Any]
            precondition(body.count == 1 && body["envContent"] as? String == "NEW=2\n")
            return (200, envelope(projectJSON.replacingOccurrences(of: "OLD=1", with: "NEW=2")))
        }
        let saved = try await client.saveProjectFile("remote", project: "p1", kind: .env, baseline: "OLD=1\n", content: "NEW=2\n")
        precondition(saved.envContent == "NEW=2\n" && writes == 1)
        await failure(status: 409) { _ = try await client.saveProjectFile("remote", project: "p1", kind: .env, baseline: "changed elsewhere", content: "new") }
        precondition(writes == 1, "A changed configuration baseline must never be overwritten")
        for status in [403, 409, 500] {
            writes = 0
            WorkspaceMockProtocol.respond { _ in writes += 1; return (status, bytes("{}")) }
            await failure(status: status, unknown: status == 500) {
                _ = try await client.saveWorkspaceFile("remote", project: "p1", path: "file.txt", baseline: "old", content: "new")
            }
            precondition(writes == 1, "File writes must never retry automatically")
        }
        WorkspaceMockProtocol.respond { _ in (200, bytes("{}")) }
        await failure(unknown: true) { _ = try await client.saveWorkspaceFile("remote", project: "p1", path: "file.txt", baseline: "old", content: "new") }
        writes = 0
        WorkspaceMockProtocol.respond { request in
            if request.httpMethod == "GET" { return (503, bytes("{}")) }
            writes += 1
            return (200, envelope(#"{"message":"Project workspace updated successfully"}"#))
        }
        await failure(unknown: true) { _ = try await client.saveWorkspaceFile("remote", project: "p1", path: "file.txt", baseline: "old", content: "new") }
        precondition(writes == 1, "A failed post-save refresh must never replay the acknowledged write")
        let operationsJSON = #"{"files":[{"modTime":"2026-11-29T10:00:00Z","mode":"drwxrwx---","name":"config","relativePath":"config","size":0,"isDirectory":true,"isSymlink":false,"editable":true},{"name":"settings.yml","relativePath":"config/settings.yml","size":3,"isDirectory":false,"isSymlink":false,"editable":true},{"name":"blob.bin","relativePath":"blob.bin","size":3,"isDirectory":false,"isSymlink":false,"editable":false,"readOnlyReason":"binary"},{"name":"git","relativePath":"git","size":0,"isDirectory":true,"isSymlink":false,"editable":true},{"name":"owned.yml","relativePath":"git/owned.yml","size":3,"isDirectory":false,"isSymlink":false,"editable":false,"readOnlyReason":"gitops_managed"},{"name":"link","relativePath":"link","size":1,"isDirectory":false,"isSymlink":true,"editable":false,"readOnlyReason":"symlink"}],"fileTreeRevision":"","fileTreeTruncated":false}"#
        let operationsTree = try decoder.decode(ArcaneWorkspace.self, from: bytes(operationsJSON))
        func file(_ path: String) -> ArcaneProjectFile {
            let entry = operationsTree.files.first { $0.id == path }!
            return ArcaneProjectFile(relativePath: path, kind: .workspace, entry: entry)
        }
        for invalid in ["", " ", ".", "..", "../secret", "a/b", "a\\b", "bad\nname", String(repeating: "a", count: 256)] {
            do { _ = try ArcaneWorkspaceMutation.validateName(invalid); fatalError("Invalid name accepted") }
            catch is ArcaneFailure { }
        }
        let normalizedName = try ArcaneWorkspaceMutation.validateName(" 配置 #1.yml ")
        precondition(normalizedName == "配置 #1.yml")
        let binaryRename = try ArcaneWorkspaceMutation.rename(file("blob.bin")).plan(name: "other.bin", project: project, workspace: operationsTree)
        precondition(binaryRename.change.operation == "rename" && binaryRename.uploads.isEmpty, "Rename binary metadata without reading or uploading content")
        let protectedEnv = project.configurationFiles.first { $0.kind == .env }!
        let blocked: [(ArcaneWorkspaceMutation, String)] = [
            (.rename(protectedEnv), "other.env"), (.rename(file("git")), "other-git"), (.rename(file("link")), "other-link"),
            (.createFile(parent: "config"), "settings.yml"), (.createFolder(parent: ""), "config"),
            (.createFile(parent: "../escape"), "file.txt"), (.createFile(parent: "blob.bin"), "file.txt"),
            (.createFile(parent: ""), "compose.yml"), (.rename(file("config/settings.yml")), "settings.yml")
        ]
        for (operation, name) in blocked {
            do { _ = try operation.plan(name: name, project: project, workspace: operationsTree); fatalError("Protected/conflicting mutation accepted") }
            catch is ArcaneFailure { }
        }
        do { _ = try ArcaneWorkspaceMutation.createFile(parent: "").plan(name: "a.txt", project: archived, workspace: operationsTree); fatalError("Archived mutation accepted") }
        catch is ArcaneFailure { }

        let operations: [(ArcaneWorkspaceMutation, String, String, String, Int)] = [
            (.createFile(parent: ""), "Caddyfile2", "create_file", "Caddyfile2", 1),
            (.createFile(parent: "config"), "配置 #1.yml", "create_file", "config/配置 #1.yml", 1),
            (.createFolder(parent: "config"), "子目录", "create_folder", "config/子目录", 0),
            (.rename(file("config/settings.yml")), "new.yml", "rename", "config/settings.yml", 0),
            (.rename(file("config")), "config-new", "rename", "config", 0)
        ]
        for (operation, name, expectedOperation, expectedPath, expectedUploads) in operations {
            writes = 0
            WorkspaceMockProtocol.respond { request in
                if request.httpMethod == "GET" { return (200, envelope(request.url!.path.hasSuffix("/compose") ? projectJSON : operationsJSON)) }
                writes += 1
                precondition(request.httpMethod == "PATCH" && request.url!.path == "/proxy/api/agents/remote/projects/p1/workspace")
                precondition(request.value(forHTTPHeaderField: "X-Api-Key") == "test-key")
                let boundary = String(request.value(forHTTPHeaderField: "Content-Type")!.split(separator: "=").last!)
                let parts = String(data: readBody(request), encoding: .utf8)!.components(separatedBy: "--" + boundary).filter { $0.contains("Content-Disposition:") }
                precondition(parts.count == expectedUploads + 1)
                let manifest = try JSONSerialization.jsonObject(with: Data(parts[0].components(separatedBy: "\r\n\r\n")[1].utf8.dropLast(2))) as! [String: Any]
                let change = (manifest["fileChanges"] as! [[String: Any]])[0]
                precondition(manifest["fileTreeRevision"] == nil && manifest.count == 1)
                precondition(change["operation"] as? String == expectedOperation && change["relativePath"] as? String == expectedPath)
                precondition(change["baselineIndex"] == nil)
                if expectedOperation == "rename" { precondition(change["newName"] as? String == name && change["uploadIndex"] == nil) }
                else if expectedOperation == "create_file" {
                    precondition(change["uploadIndex"] as? Int == 0 && parts[1].components(separatedBy: "\r\n\r\n")[1] == "\r\n")
                } else { precondition(change["newName"] == nil && change["uploadIndex"] == nil) }
                return (200, envelope(#"{"message":"Project workspace updated successfully"}"#))
            }
            _ = try await client.mutateWorkspace("remote", project: project, workspace: operationsTree, mutation: operation, name: name)
            precondition(writes == 1)
        }
        writes = 0
        WorkspaceMockProtocol.respond { request in
            if request.httpMethod == "GET" { return (200, envelope(request.url!.path.hasSuffix("/compose") ? projectJSON : operationsJSON.replacingOccurrences(of: "\"size\":3", with: "\"size\":4"))) }
            writes += 1; return (200, envelope(operationsJSON))
        }
        await failure(status: 409) { _ = try await client.mutateWorkspace("remote", project: project, workspace: operationsTree, mutation: .createFolder(parent: ""), name: "new") }
        precondition(writes == 0, "A changed directory must never be mutated using a stale draft")
        for changed in [
            operationsJSON.replacingOccurrences(of: "2026-11-29T10:00:00Z", with: "2026-11-29T10:01:00Z"),
            operationsJSON.replacingOccurrences(of: "drwxrwx---", with: "drwx------"),
            operationsJSON.replacingOccurrences(of: "\"editable\":true", with: "\"editable\":false"),
            operationsJSON.replacingOccurrences(of: "\"fileTreeTruncated\":false", with: "\"fileTreeTruncated\":true")
        ] {
            writes = 0
            WorkspaceMockProtocol.respond { request in
                if request.httpMethod == "GET" { return (200, envelope(request.url!.path.hasSuffix("/compose") ? projectJSON : changed)) }
                writes += 1; return (200, envelope(operationsJSON))
            }
            await failure(status: 409) {
                _ = try await client.mutateWorkspace("remote", project: project, workspace: operationsTree, mutation: .createFile(parent: ""), name: "Caddyfile2")
            }
            precondition(writes == 0, "Modification time, permissions and listing completeness must be checked even without a revision token")
        }
        let reordered = ArcaneWorkspace(files: operationsTree.files.reversed(), fileTreeTruncated: false)
        precondition(operationsTree.matchesSnapshot(reordered), "Listing order alone does not change the folder snapshot")
        let truncated = ArcaneWorkspace(files: operationsTree.files, fileTreeTruncated: true)
        precondition(ArcaneWorkspaceMutation.createFile(parent: "").restriction(project: project, workspace: truncated) != nil)

        // Real Arcane 3.2 listings contain an empty revision, including empty
        // roots. PATCH uses ProjectWorkspaceUpdateManifest (fileChanges only).
        let emptyJSON = #"{"files":[],"fileTreeRevision":"","fileTreeTruncated":false}"#
        for folder in ["", "config/子目录"] {
            var empty = try decoder.decode(ArcaneWorkspace.self, from: bytes(emptyJSON))
            empty.folderPath = folder
            writes = 0
            WorkspaceMockProtocol.respond { request in
                if request.httpMethod == "GET" {
                    if request.url!.path.hasSuffix("/compose") { return (200, envelope(projectJSON)) }
                    let requestedFolder = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems?.first { $0.name == "path" }?.value ?? ""
                    precondition(requestedFolder == (writes == 0 ? folder : ""))
                    return (200, envelope(emptyJSON))
                }
                writes += 1
                let body = String(data: readBody(request), encoding: .utf8)!
                precondition(!body.contains("fileTreeRevision"))
                precondition(body.contains("create_file") && body.contains("Caddyfile2"))
                return (200, envelope(#"{"message":"Project workspace updated successfully"}"#))
            }
            _ = try await client.mutateWorkspace("remote", project: project, workspace: empty,
                mutation: .createFile(parent: folder), name: "Caddyfile2")
            precondition(writes == 1, "Creating a file in a root or nested folder with an empty revision must send exactly one PATCH")
        }
        for status in [403, 409, 500] {
            writes = 0
            WorkspaceMockProtocol.respond { request in
                if request.httpMethod == "GET" { return (200, envelope(request.url!.path.hasSuffix("/compose") ? projectJSON : operationsJSON)) }
                writes += 1; return (status, bytes("{}"))
            }
            await failure(status: status, unknown: status == 500) {
                _ = try await client.mutateWorkspace("remote", project: project, workspace: operationsTree, mutation: .createFile(parent: ""), name: "new.txt")
            }
            precondition(writes == 1, "Create and rename operations must never retry automatically")
        }
        let privateHeader = "hako-private-header-fixture-f84c1d"
        WorkspaceMockProtocol.respond { _ in
            (200, try JSONSerialization.data(withJSONObject: ["success": true, "data": ["relativePath": "Caddyfile", "content": "header X-App-Token " + privateHeader, "mimeType": "text/plain", "size": 80, "editable": true]]))
        }
        let caddyFile = try await client.workspaceFile("remote", project: "p1", path: "Caddyfile")
        precondition(caddyFile.content?.contains(privateHeader) == true, "UI can read real Header values")
        let recorded = HakoLogStore.shared.snapshot().entries.map { $0.message + $0.detail }.joined()
        precondition(!recorded.contains(privateHeader), "Reading Caddyfile through the ordinary file browser must not leak Header values into Hako logs")
        print("PASS: Arcane project resolution, file paths, multipart writes, conflicts/no retry and project-file log privacy")
    }

    private static func readBody(_ request: URLRequest) -> Data {
        if let body = request.httpBody { return body }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var body = Data(); var buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: 4096)
            if count <= 0 { break }
            body.append(contentsOf: buffer.prefix(count))
        }
        return body
    }
}
