import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

struct BuildCenterKey: Hashable, Sendable {
    let applicationID: String
    let source: BuildCenterSource
}

struct BuildCenterGitHubState: Identifiable, Sendable {
    let workflow: BuildCenterGitHubWorkflow
    var runs: [BuildStatusClient.Run]?
    var error: String?
    var checkedAt: Date?
    var id: String { workflow.id }
    var hasActiveBuilds: Bool { error == nil && runs?.contains(where: \.isActive) == true }
}

struct BuildCenterSourceState: Sendable {
    var release: AppUpdateRelease?
    var local: ServiceBuildSnapshot?
    var githubBuilds: [BuildCenterGitHubState]?
    var runs: [BuildStatusClient.Run]? {
        githubBuilds.map { $0.flatMap { $0.runs ?? [] }.sorted { $0.createdAt > $1.createdAt } }
    }
    var summaryGitHubBuild: BuildCenterGitHubState? {
        if let active = githubBuilds?.first(where: \.hasActiveBuilds) { return active }
        guard let latest = runs?.first else { return nil }
        return githubBuilds?.first { $0.runs?.contains(where: { $0.id == latest.id }) == true }
    }
    var buildError: String?
    var releaseError: String?
    var checkedAt: Date?
    var buildsCheckedAt: Date?
    var releaseCheckedAt: Date?
    var hasActiveBuilds: Bool {
        buildError == nil && ((local?.isStale == false && local?.active.isEmpty == false) || githubBuilds?.contains(where: \.hasActiveBuilds) == true)
    }
}

struct BuildCenterClient {
    var session: URLSession = HTTPTransport.shared
    var token = ""

    func notificationApplication(_ notice: BuildCenterNotice, applications: [BuildCenterApplication],
                                 connection: BuildServiceConnection, preferLocal: Bool) async throws -> BuildCenterApplication {
        guard connection.isConfigured else { throw HakoError(message: "请先在应用与来源中配置构建服务。") }
        let app = applications.first { $0.serviceEnabled && $0.serviceAppID == notice.appID } ?? notice.application
        guard notice.bundleID.isEmpty || notice.bundleID == app.bundleID else {
            throw HakoError(message: "通知中的应用身份与已配置应用不一致。")
        }
        let snapshot: ServiceBuildSnapshot
        do {
            snapshot = try await local(app, connection: connection, preferLocal: preferLocal)
        } catch is CancellationError { throw CancellationError() }
        catch { throw HakoError(message: "暂时无法核实通知来源，请检查构建服务连接后重新打开通知。") }
        guard (snapshot.active + snapshot.history).contains(where: { $0.id == notice.taskID }) else {
            throw HakoError(message: "未在已配置的构建服务中找到这条任务，可能已过期或来自其他服务。")
        }
        return app
    }

    func json<T: Decodable>(_ url: URL, timeout: TimeInterval = 12) async throws -> T {
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        let (data, response) = try await HTTPTransport.data(for: request, using: session)
        guard let response = response as? HTTPURLResponse, response.statusCode == 200 else {
            throw HakoError(message: "读取失败（HTTP \((response as? HTTPURLResponse)?.statusCode ?? 0)）。")
        }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(T.self, from: data)
    }

    func local(_ app: BuildCenterApplication, connection: BuildServiceConnection, preferLocal: Bool) async throws -> ServiceBuildSnapshot {
        guard connection.isConfigured else { throw HakoError(message: "请先配置构建服务。") }
        var candidates: [URL] = []
        if preferLocal, let url = connection.appURL(app.serviceAppID, local: true)?.appendingPathComponent("build-status.json") { candidates.append(url) }
        if let url = connection.appURL(app.serviceAppID)?.appendingPathComponent("build-status.json") { candidates.append(url) }
        for (index, url) in candidates.enumerated() {
            do {
                let snapshot: ServiceBuildSnapshot = try await json(url, timeout: index == 0 && candidates.count > 1 ? 3 : 12)
                guard snapshot.appId == app.serviceAppID, snapshot.bundleId == app.bundleID else { throw HakoError(message: "构建接口返回的应用身份不匹配。") }
                return snapshot
            } catch {
                try Task.checkCancellation()
                if index == candidates.count - 1 { throw error }
            }
        }
        throw HakoError(message: "请配置构建服务地址。")
    }

    func github(_ app: BuildCenterApplication, workflow: String? = nil) throws -> BuildStatusClient {
        BuildStatusClient(repository: app.githubRepository, branch: app.githubBranch, workflow: workflow ?? app.githubWorkflow,
                          session: session, token: token)
    }

    func release(_ url: URL) async throws -> AppUpdateRelease {
        let release: AppUpdateRelease = try await json(url.appendingPathComponent("latest.json"))
        guard release.buildVersion != nil,
              release.manifest == nil || release.manifestName != nil else {
            throw HakoError(message: "发布元数据中的版本或 manifest 无效。")
        }
        return release
    }

    func fetch(_ app: BuildCenterApplication, source: BuildCenterSource, previous: BuildCenterSourceState,
               connection: BuildServiceConnection, preferLocal: Bool) async -> BuildCenterSourceState {
        if source == .service && !connection.isConfigured {
            var state = BuildCenterSourceState()
            state.buildError = "请先在应用与来源中配置构建服务。"
            return state
        }
        async let builds = fetchBuilds(app, source: source, previous: previous, connection: connection, preferLocal: preferLocal)
        async let publication = fetchRelease(app, source: source, previous: previous, connection: connection)
        var state = await builds
        let published = await publication
        state.release = published.release; state.releaseError = published.releaseError
        state.releaseCheckedAt = published.releaseCheckedAt; state.checkedAt = .now
        return state
    }

    private func fetchBuilds(_ app: BuildCenterApplication, source: BuildCenterSource,
                             previous: BuildCenterSourceState, connection: BuildServiceConnection, preferLocal: Bool) async -> BuildCenterSourceState {
        var state = previous
        do {
            if source == .service { state.local = try await local(app, connection: connection, preferLocal: preferLocal) }
            else {
                state.githubBuilds = await withTaskGroup(of: BuildCenterGitHubState.self) { group in
                    for workflow in app.githubWorkflows {
                        let cached = previous.githubBuilds?.first { $0.id == workflow.id }
                        group.addTask {
                            var result = cached ?? BuildCenterGitHubState(workflow: workflow)
                            do {
                                result.runs = try await github(app, workflow: workflow.file).runs()
                                result.error = nil; result.checkedAt = .now
                            } catch is CancellationError { return result }
                            catch { result.error = "无法更新 \(workflow.name) 构建进度，已保留上次记录。请检查网络或 GitHub 权限。" }
                            return result
                        }
                    }
                    var results: [String: BuildCenterGitHubState] = [:]
                    for await result in group { results[result.id] = result }
                    return app.githubWorkflows.compactMap { results[$0.id] }
                }
                try Task.checkCancellation()
                if state.githubBuilds?.allSatisfy({ $0.error != nil }) == true {
                    throw HakoError(message: "无法更新 GitHub 构建记录。")
                }
            }
            state.buildError = nil; state.buildsCheckedAt = .now
        } catch is CancellationError { return previous }
        catch { state.buildError = "无法更新构建记录。请检查连接、应用标识或 GitHub 权限。" }
        return state
    }

    private func fetchRelease(_ app: BuildCenterApplication, source: BuildCenterSource,
                              previous: BuildCenterSourceState, connection: BuildServiceConnection) async -> BuildCenterSourceState {
        var state = previous
        guard let url = app.releaseURL(source, connection: connection) else {
            state.release = nil; state.releaseError = nil; state.releaseCheckedAt = nil
            return state
        }
        do {
            state.release = try await release(url); state.releaseError = nil; state.releaseCheckedAt = .now
        } catch is CancellationError { return previous }
        catch { state.releaseError = "无法读取发布版本。请检查发布页地址及 latest.json。" }
        return state
    }
}
