import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class BuildCenterMockProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: (URLRequest) throws -> (Int, Data) = { _ in (500, Data()) }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let (status, data) = try Self.handler(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@main struct BuildCenterTests {
    static func main() async throws {
        let emptyConnection = BuildServiceConnection()
        precondition(emptyConnection.name.isEmpty && emptyConnection.publicURL.isEmpty && emptyConnection.localURL.isEmpty)
        precondition(emptyConnection.isEmpty && !emptyConnection.isConfigured && emptyConnection.displayName == "构建服务")
        precondition(BuildCenterConfiguration().validationMessage == nil)
        var connection = BuildServiceConnection(name: "测试服务", publicURL: "https://build.example.com/ios/", localURL: "http://build.local/ios/")
        precondition(connection.validationMessage == nil)
        precondition(connection.appURL("reader")!.absoluteString == "https://build.example.com/ios/reader/")
        precondition(connection.appURL("../private") == nil)
        for url in ["http://example.com", "https://user:secret@example.com", "https://example.com/?key=secret", "https://example.com/#x", "file:///tmp"] {
            connection.publicURL = url; precondition(connection.validationMessage != nil)
        }
        connection.publicURL = "https://build.example.com/ios/"
        var normalized = connection; normalized.publicURL = " HTTPS://BUILD.EXAMPLE.COM:443/ios/\n"
        precondition(normalized.isConfigured && normalized.appURL("reader")!.host == "build.example.com")
        var app = BuildCenterApplication(); app.name = "Reader"; app.bundleID = "me.example.reader"; app.serviceAppID = "reader"
        precondition(app.validationMessage == nil && app.sources == [.service])
        precondition(app.iconData == nil)
        var iconApp = app
        iconApp.iconData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jK1kAAAAASUVORK5CYII=")!
        let iconRestored = try JSONDecoder().decode(BuildCenterApplication.self, from: JSONEncoder().encode(iconApp))
        precondition(iconRestored == iconApp && iconRestored.validationMessage == nil)
        iconApp.iconData = nil
        let iconRemoved = try JSONDecoder().decode(BuildCenterApplication.self, from: JSONEncoder().encode(iconApp))
        precondition(iconRemoved.iconData == nil)
        iconApp.iconData = Data(repeating: 0, count: BuildCenterApplication.maximumIconBytes + 1)
        precondition(iconApp.validationMessage != nil)
        precondition(BuildCenterConfiguration(connection: emptyConnection, applications: [app]).validationMessage == nil)
        precondition(BuildCenterConfiguration(connection: .init(name: "未完成", publicURL: "", localURL: "")).validationMessage != nil)
        var config = BuildCenterConfiguration(connection: connection, applications: [app])
        precondition(config.validationMessage == nil && config.applications.count == 1)
        precondition(BuildCenterApplication.hako.id == BuildCenterApplication.hako.id)
        config.applications.append(.hako); precondition(config.validationMessage != nil)
        config.applications = [app, app]; precondition(config.validationMessage != nil)
        config.applications = [app]
        let restored = try JSONDecoder().decode(BuildCenterConfiguration.self, from: JSONEncoder().encode(config))
        precondition(restored == config)
        var duplicate = app; duplicate.id = UUID().uuidString; duplicate.bundleID = "me.example.another"
        config.applications = [app, duplicate]; precondition(config.validationMessage != nil)
        config.applications = [app]
        var invalid = app; invalid.serviceEnabled = false; precondition(invalid.validationMessage != nil)
        invalid = app; invalid.serviceAppID = "../other"; precondition(invalid.validationMessage != nil)
        invalid = app; invalid.bundleID = ""; precondition(invalid.validationMessage != nil)
        app.githubEnabled = true; app.githubRepository = "owner/reader"; app.githubBranch = "feature/iOS+build"; app.githubWorkflow = "publish.yml"
        precondition(app.validationMessage == nil)

        let sessionConfig = URLSessionConfiguration.ephemeral; sessionConfig.protocolClasses = [BuildCenterMockProtocol.self]
        let client = BuildCenterClient(session: URLSession(configuration: sessionConfig), token: "fixture-token")
        BuildCenterMockProtocol.handler = { _ in preconditionFailure("Unconfigured service made a network request") }
        let unconfigured = await client.fetch(app, source: .service, previous: .init(), connection: emptyConnection, preferLocal: true)
        precondition(unconfigured.buildError != nil && unconfigured.local == nil && unconfigured.release == nil && unconfigured.checkedAt == nil)
        func json(_ text: String) -> Data { Data(text.utf8) }
        let snapshot = #"{"appId":"reader","bundleId":"me.example.reader","stale":false,"updatedAt":"2026-12-04T06:00:00Z","active":[],"history":[{"id":"11111111111111111111111111111111","target":"Reader","createdAt":"2026-12-04T05:00:00Z","state":"failed","currentStage":"custom-phase","stages":{"custom-phase":"failed"}}]}"#
        BuildCenterMockProtocol.handler = { request in
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil, "GitHub token escaped to a configured release service")
            if request.url!.lastPathComponent == "build-status.json" { return (200, json(snapshot)) }
            return (200, json(#"{"version":"1.0.2","build":"12","builtAt":"2026-12-04T05:00:00Z","manifest":"manifest-0123456789abcdef.plist"}"#))
        }
        let first = await client.fetch(app, source: .service, previous: .init(), connection: connection, preferLocal: false)
        precondition(first.buildError == nil && first.releaseError == nil && first.release?.version == "1.0.2")
        precondition(first.local?.history.first?.currentStage == "custom-phase")
        precondition(first.local?.history.first?.statusText == "失败")
        BuildCenterMockProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let offline = await client.fetch(app, source: .service, previous: first, connection: connection, preferLocal: false)
        precondition(offline.buildError != nil && offline.releaseError != nil)
        precondition(offline.release?.version == first.release?.version && offline.local?.history.first?.id == first.local?.history.first?.id)
        precondition(offline.buildsCheckedAt == first.buildsCheckedAt && offline.releaseCheckedAt == first.releaseCheckedAt)
        BuildCenterMockProtocol.handler = { _ in (200, json(snapshot.replacingOccurrences(of: "reader", with: "another-app"))) }
        do { _ = try await client.local(app, connection: connection, preferLocal: false); preconditionFailure("Accepted another app's snapshot") }
        catch is HakoError {}

        BuildCenterMockProtocol.handler = { request in
            if request.url!.path.contains("workflows") {
                precondition(request.url!.path == "/repos/owner/reader/actions/workflows/publish.yml/runs")
                let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
                precondition(query.first(where: { $0.name == "branch" })?.value == "feature/iOS+build")
                precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
                return (200, json(#"{"workflow_runs":[{"id":51,"run_number":9,"run_attempt":2,"status":"in_progress","created_at":"2026-12-04T05:00:00Z"}]}"#))
            }
            precondition(request.url!.path == "/repos/owner/reader/actions/runs/51/attempts/2/jobs")
            return (200, json(#"{"jobs":[{"id":1,"name":"Custom iOS build","status":"in_progress","steps":[{"name":"Archive","status":"in_progress"}]}]}"#))
        }
        let github = try client.github(app)
        let runs = try await github.runs(); precondition(runs.count == 1 && runs[0].isActive)
        let jobs = try await github.jobs(for: runs[0]); precondition(jobs[0].name == "Custom iOS build" && jobs[0].activeStep == "Archive")
        let custom = await client.fetch(app, source: .github, previous: .init(), connection: connection, preferLocal: false)
        precondition(custom.githubBuilds?.count == 1 && custom.githubBuilds?.first?.workflow.file == "publish.yml")
        precondition(custom.hasActiveBuilds && custom.runs?.first?.id == 51)

        let workflows = ["ios.yml": 101, "server.yml": 102, "windows.yml": 103, "android.yml": 104]
        let hako = BuildCenterApplication.hako
        precondition(hako.githubWorkflows.map(\.name) == ["Hako", "Sora", "Kage", "Nami"])
        BuildCenterMockProtocol.handler = { request in
            if request.url!.host == "stacklix.github.io" {
                precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
                return (200, json(#"{"version":"1.0.2","build":"12","builtAt":"2026-12-04T05:00:00Z"}"#))
            }
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-token")
            let file = String(request.url!.path.split(separator: "/").dropLast().last!)
            let id = workflows[file]!
            precondition(request.url!.path == "/repos/stacklix/hako/actions/workflows/\(file)/runs")
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
            precondition(query.first(where: { $0.name == "branch" })?.value == "master")
            let status = file == "server.yml" ? #""status":"in_progress""# : #""status":"completed","conclusion":"success""#
            return (200, json("{\"workflow_runs\":[{\"id\":\(id),\"run_number\":9,\"run_attempt\":2,\(status),\"created_at\":\"2026-12-04T05:00:00Z\"}]}"))
        }
        let allBuilds = await client.fetch(hako, source: .github, previous: .init(), connection: connection, preferLocal: false)
        precondition(allBuilds.githubBuilds?.map(\.workflow.file) == hako.githubWorkflows.map(\.file))
        precondition(allBuilds.githubBuilds?.allSatisfy { $0.error == nil && $0.checkedAt != nil } == true)
        precondition(allBuilds.runs?.count == 4 && allBuilds.hasActiveBuilds)
        let sora = allBuilds.githubBuilds!.first { $0.workflow.name == "Sora" }!
        precondition(sora.runs?.first?.id == 102 && sora.hasActiveBuilds)
        precondition(allBuilds.summaryGitHubBuild?.id == "server.yml")
        for selected in hako.githubWorkflows {
            var state = BuildCenterSourceState()
            state.githubBuilds = hako.githubWorkflows.map { workflow in
                let active = workflow.id == selected.id
                let run = BuildStatusClient.Run(id: workflows[workflow.file]!, runNumber: 1, runAttempt: 1,
                    status: active ? "in_progress" : "completed", conclusion: active ? nil : "success", createdAt: .now)
                return BuildCenterGitHubState(workflow: workflow, runs: [run])
            }
            precondition(state.summaryGitHubBuild?.id == selected.id, "Summary must describe the active workflow")
        }
        var completed = BuildCenterSourceState()
        completed.githubBuilds = hako.githubWorkflows.enumerated().map { index, workflow in
            BuildCenterGitHubState(workflow: workflow, runs: [BuildStatusClient.Run(id: workflows[workflow.file]!,
                runNumber: 1, runAttempt: 1, status: "completed", conclusion: "success", createdAt: Date(timeIntervalSince1970: Double(index)))])
        }
        precondition(completed.summaryGitHubBuild?.id == "android.yml")
        BuildCenterMockProtocol.handler = { request in
            if request.url!.host == "stacklix.github.io" { return (503, Data()) }
            let file = String(request.url!.path.split(separator: "/").dropLast().last!)
            if file == "server.yml" { return (403, Data()) }
            let id = workflows[file]!
            return (200, json("{\"workflow_runs\":[{\"id\":\(id),\"run_number\":10,\"run_attempt\":1,\"status\":\"queued\",\"created_at\":\"2026-12-04T06:00:00Z\"}]}"))
        }
        let partial = await client.fetch(hako, source: .github, previous: allBuilds, connection: connection, preferLocal: false)
        let retained = partial.githubBuilds!.first { $0.workflow.name == "Sora" }!
        precondition(retained.error != nil && retained.runs?.first?.id == 102 && retained.checkedAt == sora.checkedAt)
        precondition(!retained.hasActiveBuilds && partial.hasActiveBuilds)
        precondition(partial.summaryGitHubBuild?.id == "ios.yml", "Unavailable cached workflows must not override a fresh active build")
        precondition(partial.githubBuilds!.filter { $0.workflow.name != "Sora" }.allSatisfy { $0.error == nil && $0.runs?.first?.runNumber == 10 })
        precondition(partial.releaseError != nil && partial.release?.version == allBuilds.release?.version)
        BuildCenterMockProtocol.handler = { request in
            precondition(request.url!.path == "/repos/stacklix/hako/actions/runs/102/attempts/2/jobs")
            return (200, json(#"{"jobs":[{"id":2,"name":"Publish Sora","status":"in_progress","steps":[{"name":"Push image","status":"in_progress"}]}]}"#))
        }
        let soraJobs = try await client.github(hako, workflow: sora.workflow.file).jobs(for: sora.runs![0])
        precondition(soraJobs.first?.activeStep == "Push image")
        BuildCenterMockProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let allOffline = await client.fetch(hako, source: .github, previous: allBuilds, connection: connection, preferLocal: false)
        precondition(allOffline.buildError != nil && !allOffline.hasActiveBuilds)
        precondition(allOffline.runs?.count == 4 && allOffline.buildsCheckedAt == allBuilds.buildsCheckedAt)
        precondition(allOffline.githubBuilds?.allSatisfy { $0.error != nil } == true)
        for status in ["queued", "waiting", "pending", "requested", "in_progress", "completed", "unknown"] {
            let run = BuildStatusClient.Run(id: 1, runNumber: 1, runAttempt: 1, status: status, conclusion: nil, createdAt: .now)
            precondition(run.isActive == ["queued", "waiting", "pending", "requested", "in_progress"].contains(status))
        }
        for conclusion in ["success", "failure", "cancelled"] {
            let run = BuildStatusClient.Run(id: 1, runNumber: 1, runAttempt: 1, status: "completed", conclusion: conclusion, createdAt: .now)
            precondition(!run.isActive)
        }
        for status in [401, 403, 404, 429, 500] {
            BuildCenterMockProtocol.handler = { _ in (status, Data()) }
            do { _ = try await github.runs(); preconditionFailure("Accepted HTTP error") } catch is HakoError {}
        }
        let noticeData: [AnyHashable: Any] = ["appId":"reader", "taskId":String(repeating: "1", count: 32), "appName":"Reader", "bundleId":"me.example.reader", "sourceURL":"https://build.example.com/ios/"]
        let notice = BuildCenterNotice(noticeData)!
        precondition(notice.application.serviceAppID == "reader")
        precondition(BuildCenterNotice(["appId":"../private"]) == nil)
        var noSource = noticeData; noSource.removeValue(forKey: "sourceURL")
        var aliasInfo = noticeData; aliasInfo["sourceURL"] = "https://notifications.example.com/another-entry/"
        let alias = BuildCenterNotice(aliasInfo)!
        var invalidSource = noticeData; invalidSource["sourceURL"] = "not a URL"
        let notices = [notice, alias, BuildCenterNotice(noSource)!, BuildCenterNotice(invalidSource)!]
        precondition(notices.allSatisfy { $0 == notice }, "Notification identity must not depend on a source URL")
        for preferLocal in [false, true] {
            BuildCenterMockProtocol.handler = { request in
                precondition(request.url!.host == (preferLocal ? "build.local" : "build.example.com"))
                precondition(request.url!.path == "/ios/reader/build-status.json")
                precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
                return (200, json(snapshot))
            }
            for candidate in notices {
                let verified = try await client.notificationApplication(candidate, applications: [.hako, app], connection: connection, preferLocal: preferLocal)
                precondition(verified.id == app.id, "Verified tasks must open independently of the notification URL")
            }
        }
        let untracked = try await client.notificationApplication(alias, applications: [.hako], connection: connection, preferLocal: true)
        precondition(untracked.serviceAppID == "reader" && untracked.bundleID == "me.example.reader")
        BuildCenterMockProtocol.handler = { _ in preconditionFailure("Invalid notification identity made a network request") }
        var wrongIdentity = aliasInfo; wrongIdentity["bundleId"] = "me.example.wrong"
        do {
            _ = try await client.notificationApplication(BuildCenterNotice(wrongIdentity)!, applications: [app], connection: connection, preferLocal: false)
            preconditionFailure("Accepted another application's notification")
        } catch is HakoError {}
        do {
            _ = try await client.notificationApplication(alias, applications: [app], connection: emptyConnection, preferLocal: false)
            preconditionFailure("Accepted an unconfigured service")
        } catch is HakoError {}
        for invalidSnapshot in [snapshot.replacingOccurrences(of: String(repeating: "1", count: 32), with: String(repeating: "2", count: 32)),
                                snapshot.replacingOccurrences(of: "me.example.reader", with: "me.example.wrong")] {
            BuildCenterMockProtocol.handler = { request in
                precondition(request.url!.host == "build.example.com", "Notification URL must never be fetched")
                return (200, json(invalidSnapshot))
            }
            for candidate in notices {
                do {
                    _ = try await client.notificationApplication(candidate, applications: [app], connection: connection, preferLocal: false)
                    preconditionFailure("Accepted an unverified service or task")
                } catch is HakoError {}
            }
        }
        BuildCenterMockProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await client.notificationApplication(alias, applications: [app], connection: connection, preferLocal: false)
            preconditionFailure("Accepted an unreachable service")
        } catch let error as HakoError { precondition(error.message.contains("连接") && !error.message.contains("尚未配置")) }
        print("PASS: built-in protection, configuration, generic endpoints, app isolation, independent source errors, retained snapshots, numeric releases, four GitHub workflows, per-workflow failures, branch and attempt routing, URL-independent notification identity and configured-service task verification")
    }
}
