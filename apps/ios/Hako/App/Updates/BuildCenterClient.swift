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
    var releaseBaseURL: URL?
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
        buildError == nil && ((local.map { snapshot in snapshot.active.contains { !snapshot.isStale || $0.isPendingSubmission } } ?? false) || githubBuilds?.contains(where: \.hasActiveBuilds) == true)
    }
}

struct BuildCenterNotificationDestination: Sendable {
    let application: BuildCenterApplication
    let task: ServiceBuildTask
}

struct BuildServiceSubmission: Decodable, Sendable {
    let bundleId: String
    let task: ServiceBuildTask
}

struct BuildServiceSubmissionFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct BuildCenterClient {
    var session: URLSession = HTTPTransport.shared
    var token = ""
    var waitForNotificationRefresh: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }
    var waitForStatusRefresh: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(2)) }

    func submit(_ application: BuildCenterApplication, summary: String, requestID: UUID,
                connection: BuildServiceConnection, serviceToken: String = "", endpoint selectedEndpoint: URL? = nil) async throws -> BuildServiceSubmission {
        guard application.serviceEnabled, connection.isConfigured,
              let endpoint = selectedEndpoint ?? connection.buildTriggerURL else {
            throw BuildServiceSubmissionFailure(message: "请先选择公网入口并在构建服务中填写构建触发路径。")
        }
        let summary = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !summary.isEmpty, summary.utf16.count <= 300 else {
            throw BuildServiceSubmissionFailure(message: "请填写不超过 300 字的本次变更摘要。")
        }
        struct Request: Encodable { let bundleId: String; let summary: String }
        var request = URLRequest(url: endpoint, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.httpBody = try JSONEncoder().encode(Request(bundleId: application.bundleID, summary: summary))
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(requestID.uuidString.lowercased(), forHTTPHeaderField: "Idempotency-Key")
        let serviceToken = BuildServiceToken.normalized(serviceToken)
        if let message = BuildServiceToken.validationMessage(serviceToken) {
            throw BuildServiceSubmissionFailure(message: message)
        }
        if !serviceToken.isEmpty {
            request.setValue("Bearer " + serviceToken, forHTTPHeaderField: "Authorization")
        }
        let data: Data
        let response: URLResponse
        do { (data, response) = try await HTTPTransport.data(for: request, using: session, secrets: serviceToken.isEmpty ? [] : [serviceToken]) }
        catch { throw BuildServiceSubmissionFailure(message: "提交结果未确认，请先刷新构建记录后再重试。") }
        guard let response = response as? HTTPURLResponse else {
            throw BuildServiceSubmissionFailure(message: "提交结果未确认，请先刷新构建记录。")
        }
        guard [200, 202].contains(response.statusCode) else {
            let message: String
            switch response.statusCode {
            case 401, 403: message = "构建服务拒绝了请求，请检查构建服务 Token 和构建权限。"
            case 404, 405: message = "构建触发接口不可用，请检查配置的完整地址。"
            case 409: message = "此应用已有进行中的构建，请刷新构建记录。"
            case 429: message = "构建请求过于频繁，请稍后重试。"
            default: message = "构建服务未确认提交（HTTP \(response.statusCode)），请先刷新构建记录。"
            }
            throw BuildServiceSubmissionFailure(message: message)
        }
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        guard let result = try? decoder.decode(BuildServiceSubmission.self, from: data),
              result.bundleId == application.bundleID,
              !result.task.id.isEmpty, ["queued", "running", "stalled", "succeeded", "failed", "cancelled", "interrupted"].contains(result.task.state),
              result.task.submissionId == nil || result.task.submissionId == requestID.uuidString.lowercased(),
              result.task.summary == summary else {
            throw BuildServiceSubmissionFailure(message: "提交结果未确认，服务返回的任务信息不匹配，请刷新构建记录。")
        }
        return result
    }

    func notificationDestination(_ notice: BuildCenterNotice, applications: [BuildCenterApplication],
                                 connection: BuildServiceConnection, preferLocal: Bool) async throws -> BuildCenterNotificationDestination {
        guard connection.isConfigured else { throw HakoError(message: "请先在应用与来源中配置构建服务。") }
        let app = applications.first { $0.serviceEnabled && $0.serviceAppID == notice.appID } ?? notice.application
        guard notice.bundleID.isEmpty || notice.bundleID == app.bundleID else {
            throw HakoError(message: "通知中的应用身份与已配置应用不一致。")
        }
        let startedAt = Date(timeIntervalSince1970: floor(Date.now.timeIntervalSince1970))
        let publicBase = connection.publicBaseURL
        var initialUpdate: Date?
        for attempt in 0..<3 {
            try Task.checkCancellation()
            let snapshot: ServiceBuildSnapshot
            do { snapshot = try await local(app, connection: connection, preferLocal: preferLocal, publicBase: publicBase) }
            catch {
                try Task.checkCancellation()
                if error is CancellationError { throw error }
                throw HakoError(message: "暂时无法获取最新构建状态，请检查构建服务连接后重试。")
            }
            try Task.checkCancellation()
            if let task = (snapshot.active + snapshot.history).first(where: { $0.id == notice.taskID }) {
                return BuildCenterNotificationDestination(application: app, task: task)
            }
            if let initialUpdate, !snapshot.isStale, snapshot.updatedAt > initialUpdate, snapshot.updatedAt >= startedAt {
                throw HakoError(message: "刷新后的最近构建记录未包含这条任务，可能已超出最近记录范围。")
            }
            if initialUpdate == nil { initialUpdate = snapshot.updatedAt }
            if attempt < 2 { try await waitForNotificationRefresh() }
        }
        throw HakoError(message: "构建状态尚未更新，暂时无法确认这条任务。请稍后重新检查。")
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
        try await local(app, connection: connection, preferLocal: preferLocal, publicBase: connection.publicBaseURL)
    }

    private func local(_ app: BuildCenterApplication, connection: BuildServiceConnection, preferLocal: Bool, publicBase: URL?) async throws -> ServiceBuildSnapshot {
        guard connection.isConfigured else { throw HakoError(message: "请先配置构建服务。") }
        var candidates: [URL] = []
        if preferLocal, let url = connection.appURL(app.serviceAppID, local: true)?.appendingPathComponent("build-status.json") { candidates.append(url) }
        if let publicBase, let url = connection.appURL(app.serviceAppID, publicBase: publicBase)?.appendingPathComponent("build-status.json") { candidates.append(url) }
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
        throw HakoPublicConnectionError.missing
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

    private enum Response: Sendable {
        case builds(BuildCenterSourceState)
        case publication(BuildCenterSourceState)
    }

    func fetch(_ app: BuildCenterApplication, source: BuildCenterSource, previous: BuildCenterSourceState,
               connection: BuildServiceConnection, preferLocal: Bool,
               onPartial: @Sendable (BuildCenterSourceState) async -> Void = { _ in }) async -> BuildCenterSourceState {
        if source == .service && !connection.isConfigured {
            var state = BuildCenterSourceState()
            state.buildError = connection.isEmpty ? "请先在应用与来源中配置构建服务。" : connection.validationMessage
            return state
        }
        let publicBase = source == .service ? connection.publicBaseURL : nil
        if source == .service && publicBase == nil && (!preferLocal || connection.appURL(app.serviceAppID, local: true) == nil) {
            var state = BuildCenterSourceState()
            state.buildError = HakoPublicConnectionError.missing.localizedDescription
            state.releaseError = state.buildError
            return state
        }
        let releaseBase = source == .service ? publicBase.flatMap { connection.appURL(app.serviceAppID, publicBase: $0) } : app.releaseURL(source, connection: connection)
        return await withTaskGroup(of: Response.self) { group in
            group.addTask {
                .builds(await fetchBuilds(app, source: source, previous: previous, connection: connection,
                                          preferLocal: preferLocal, publicBase: publicBase))
            }
            group.addTask { .publication(await fetchRelease(releaseBase, previous: previous)) }
            var state = previous
            for await response in group {
                guard !Task.isCancelled else { return previous }
                switch response {
                case .builds(let builds):
                    state.local = builds.local
                    state.githubBuilds = builds.githubBuilds
                    state.buildError = builds.buildError
                    state.buildsCheckedAt = builds.buildsCheckedAt
                case .publication(let published):
                    state.release = published.release
                    state.releaseError = published.releaseError
                    state.releaseBaseURL = published.releaseBaseURL
                    state.releaseCheckedAt = published.releaseCheckedAt
                    if source == .service && publicBase == nil { state.releaseError = HakoPublicConnectionError.missing.localizedDescription }
                }
                if !group.isEmpty { await onPartial(state) }
            }
            state.checkedAt = .now
            return state
        }
    }

    private func fetchBuilds(_ app: BuildCenterApplication, source: BuildCenterSource,
                             previous: BuildCenterSourceState, connection: BuildServiceConnection, preferLocal: Bool, publicBase: URL?) async -> BuildCenterSourceState {
        var state = previous
        do {
            if source == .service {
                // A service can return its cached snapshot while refreshing in the background.
                // Give that refresh a bounded chance to finish before the normal polling interval.
                for attempt in 0..<3 {
                    try Task.checkCancellation()
                    let snapshot = try await local(app, connection: connection, preferLocal: preferLocal, publicBase: publicBase)
                    state.local = snapshot
                    if !snapshot.isStale || attempt == 2 { break }
                    try await waitForStatusRefresh()
                }
            }
            else {
                state.githubBuilds = await withTaskGroup(of: BuildCenterGitHubState.self) { group in
                    for workflow in app.githubWorkflows {
                        let cached = previous.githubBuilds?.first { $0.id == workflow.id }
                        group.addTask {
                            var result = cached ?? BuildCenterGitHubState(workflow: workflow)
                            do {
                                let client = try github(app, workflow: workflow.file)
                                var runs = try await client.runs()
                                if let latest = runs.first, latest.status == "completed", latest.conclusion == "success" {
                                    if let known = cached?.runs?.first(where: { $0.id == latest.id && $0.runAttempt == latest.runAttempt }),
                                       let completedAt = known.completedAt {
                                        runs[0].completedAt = completedAt
                                    } else {
                                        do {
                                            let jobs = try await client.jobs(for: latest)
                                            if !jobs.isEmpty, jobs.allSatisfy({ $0.status == "completed" && ($0.completedAt != nil || $0.conclusion == "skipped") }) {
                                                runs[0].completedAt = jobs.compactMap(\.completedAt).max()
                                            }
                                        } catch is CancellationError { throw CancellationError() }
                                        catch { /* Completion metadata must not hide a successfully read build status. */ }
                                    }
                                }
                                result.runs = runs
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
        catch {
            state.buildError = source == .service
                ? "无法更新构建记录。请检查构建服务连接和应用标识。"
                : "无法更新 GitHub 构建记录。请检查网络或 GitHub 权限。"
        }
        return state
    }

    private func fetchRelease(_ url: URL?, previous: BuildCenterSourceState) async -> BuildCenterSourceState {
        var state = previous
        if previous.releaseBaseURL != url {
            state.release = nil; state.releaseCheckedAt = nil
        }
        state.releaseBaseURL = url
        guard let url else {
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
