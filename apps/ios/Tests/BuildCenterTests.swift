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

private actor ResponseGate {
    private var isOpen = false
    func open() { isOpen = true }
    func wait() async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !isOpen {
            precondition(ContinuousClock.now < deadline, "The first result was not published independently")
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}

@main struct BuildCenterTests {
    static func main() async throws {
        let emptyConnection = BuildServiceConnection()
        precondition(emptyConnection.name.isEmpty && emptyConnection.publicPath == nil && emptyConnection.localURL.isEmpty)
        precondition(emptyConnection.isEmpty && !emptyConnection.isConfigured && emptyConnection.displayName == "构建服务")
        precondition(BuildCenterConfiguration().validationMessage == nil)
        let native: [AnyHashable: Any] = ["aps": ["alert": ["title": "构建完成", "body": "新版本已发布"]],
            "type": "build_result", "notificationId": "gateway-generated", "appId": "reader", "appName": "Reader",
            "bundleId": "me.example.reader", "taskId": String(repeating: "a", count: 32)]
        let nativeNotice = BuildCenterNotice(native)!
        precondition(nativeNotice.appID == "reader" && nativeNotice.bundleID == "me.example.reader"
                     && nativeNotice.taskID == String(repeating: "a", count: 32), "Native APNs custom data must reuse build task routing")
        var primary = HakoPublicConnection(name: "主要入口", address: "https://build.example.com")
        primary = try primary.normalized()
        try HakoRouteTokens.publicConnections.save(primary)
        var connection = BuildServiceConnection(name: "测试服务", publicPath: "/ios/", localURL: "http://build.local/ios/")
        precondition(connection.validationMessage == nil)
        precondition(connection.appURL("reader")!.absoluteString == "https://build.example.com/ios/reader/")
        precondition(connection.appURL("../private") == nil)
        for path in ["http://example.com", "//example.com/ios", "/ios?key=secret", "/ios#x", "/../ios/", "/%2e%2e/ios/", "/ios\\private", "ios/"] {
            connection.publicPath = path; precondition(connection.validationMessage != nil)
        }
        connection.publicPath = "/ios/"
        let secondary = try HakoPublicConnection(name: "备用入口", address: "https://secondary.example.com:9443/gateway/").normalized()
        try HakoRouteTokens.publicConnections.save(secondary)
        try HakoRouteTokens.publicConnections.select(secondary.id)
        precondition(connection.appURL("reader")!.absoluteString == "https://secondary.example.com:9443/gateway/ios/reader/")
        precondition(connection.appURL("reader", local: true)!.absoluteString == "http://build.local/ios/reader/")
        var noPath = connection; noPath.publicPath = nil
        precondition(noPath.servicePath.isEmpty && noPath.publicBaseURL == nil && noPath.appURL("hako") == nil)
        precondition(!noPath.isConfigured && noPath.validationMessage == "请填写公网服务路径。")
        precondition(BuildCenterConfiguration(connection: noPath).validationMessage == nil,
                     "An incomplete path must remain editable without losing the other saved settings")
        noPath.publicPath = ""
        precondition(noPath.publicBaseURL == nil && noPath.appURL("hako") == nil)
        precondition(emptyConnection.appURL("hako") == nil, "Unconfigured services must not subscribe or make requests")
        let encodedConnection = String(decoding: try JSONEncoder().encode(connection), as: UTF8.self)
        precondition(!encodedConnection.contains("publicURL") && !encodedConnection.contains("build.example.com"))
        let savedConnection = try JSONDecoder().decode(BuildServiceConnection.self, from: Data(#"{"name":"现有服务","publicURL":"https://unused.example.com/old/","triggerURL":"https://unused.example.com/build","localURL":""}"#.utf8))
        precondition(savedConnection.publicBaseURL == nil && savedConnection.appURL("hako") == nil,
                     "Neither a removed service domain nor a missing service path may supply an address")
        precondition(savedConnection.triggerPath == nil && savedConnection.buildTriggerURL == nil)
        try HakoRouteTokens.publicConnections.select(primary.id)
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
        precondition(BuildCenterConfiguration(connection: .init(name: "未完成", publicPath: "https://example.com", localURL: "")).validationMessage != nil)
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
        let client = BuildCenterClient(session: URLSession(configuration: sessionConfig), token: "fixture-token",
                                       waitForNotificationRefresh: {}, waitForStatusRefresh: {})
        BuildCenterMockProtocol.handler = { _ in preconditionFailure("An empty service path must not make a request") }
        let missingPath = await client.fetch(app, source: .service, previous: .init(), connection: noPath, preferLocal: false)
        precondition(missingPath.release == nil && missingPath.local == nil && missingPath.buildError == "请填写公网服务路径。")
        precondition(connection.triggerPath == nil && connection.buildTriggerURL == nil)
        var submitConnection = connection
        submitConnection.triggerPath = "/custom/start"
        precondition(submitConnection.isConfigured && submitConnection.buildTriggerURL?.path == "/custom/start")
        try HakoRouteTokens.publicConnections.save(secondary)
        try HakoRouteTokens.publicConnections.select(secondary.id)
        precondition(submitConnection.buildTriggerURL?.absoluteString == "https://secondary.example.com:9443/gateway/custom/start")
        try HakoRouteTokens.publicConnections.select(primary.id)
        let selectedTrigger = submitConnection.buildTriggerURL!
        let submittedConfiguration = try JSONDecoder().decode(BuildServiceConnection.self, from: JSONEncoder().encode(submitConnection))
        precondition(submittedConfiguration == submitConnection)
        let encodedSubmission = String(decoding: try JSONEncoder().encode(submitConnection), as: UTF8.self)
        precondition(!encodedSubmission.contains("triggerURL"))
        for path in ["file:///tmp/run", "https://example.com/start", "//example.com/start", "/start?token=secret", "/start#x", "/../start", "invalid"] {
            var bad = connection; bad.triggerPath = path; precondition(bad.validationMessage != nil && bad.buildTriggerURL == nil)
        }
        var emptyTrigger = connection; emptyTrigger.triggerPath = ""
        precondition(emptyTrigger.buildTriggerURL == nil)
        func requestBody(_ request: URLRequest) throws -> [String: String] {
            var data = request.httpBody ?? Data()
            if let stream = request.httpBodyStream, data.isEmpty {
                stream.open(); defer { stream.close() }
                var bytes = [UInt8](repeating: 0, count: 1024)
                while stream.hasBytesAvailable {
                    let count = stream.read(&bytes, maxLength: bytes.count)
                    precondition(count >= 0)
                    if count == 0 { break }
                    data.append(contentsOf: bytes.prefix(count))
                }
            }
            return try JSONDecoder().decode([String: String].self, from: data)
        }
        let submitID = UUID()
        var submitRequests = 0
        BuildCenterMockProtocol.handler = { request in
            submitRequests += 1
            precondition(request.timeoutInterval == 15, "Acceptance must not wait for source preparation")
            precondition(request.httpMethod == "POST" && request.url == selectedTrigger)
            precondition(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil, "GitHub credentials leaked to build service")
            precondition(request.value(forHTTPHeaderField: "Idempotency-Key") == submitID.uuidString.lowercased())
            let body = try requestBody(request)
            precondition(Set(body.keys) == ["bundleId", "summary"] && body["summary"] == "改进构建界面")
            let task: [String: Any] = ["id": "service-task-1", "target": "Reader", "createdAt": "2026-12-05T03:00:00Z",
                "summary": body["summary"]!, "state": "queued", "stages": ["prepare": "pending"]]
            return (202, try JSONSerialization.data(withJSONObject: ["bundleId": body["bundleId"]!, "task": task]))
        }
        let submitted = try await client.submit(app, summary: " 改进构建界面\n", requestID: submitID, connection: submitConnection)
        precondition(submitted.bundleId == app.bundleID && submitted.task.state == "queued")
        let selectedHandler = BuildCenterMockProtocol.handler
        try HakoRouteTokens.publicConnections.select(secondary.id)
        BuildCenterMockProtocol.handler = { request in
            precondition(request.url == selectedTrigger && request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-endpoint-token",
                         "A submission must keep the endpoint for which its Token was read")
            var checked = request; checked.setValue(nil, forHTTPHeaderField: "Authorization")
            return try selectedHandler(checked)
        }
        _ = try await client.submit(app, summary: "改进构建界面", requestID: submitID, connection: submitConnection,
                                    serviceToken: "fixture-endpoint-token", endpoint: selectedTrigger)
        try HakoRouteTokens.publicConnections.select(primary.id)
        BuildCenterMockProtocol.handler = selectedHandler
        var secondApp = app; secondApp.bundleID = "me.example.other"
        let secondSubmission = try await client.submit(secondApp, summary: "改进构建界面", requestID: submitID, connection: submitConnection)
        precondition(secondSubmission.bundleId == secondApp.bundleID && submitRequests == 3)
        let submissionWithCredential = BuildCenterMockProtocol.handler
        BuildCenterMockProtocol.handler = { request in
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-build-service-token")
            var withoutCredential = request; withoutCredential.setValue(nil, forHTTPHeaderField: "Authorization")
            return try submissionWithCredential(withoutCredential)
        }
        _ = try await client.submit(app, summary: "改进构建界面", requestID: submitID, connection: submitConnection,
                                    serviceToken: "fixture-build-service-token")
        for token in ["fixture-build-service-token", " \tfixture-build-service-token\r\n", "\u{00A0}fixture-build-service-token\u{3000}"] {
            precondition(BuildServiceToken.normalized(token) == "fixture-build-service-token")
            precondition(BuildServiceToken.validationMessage(token) == nil, "Pasted surrounding whitespace must not disable saving a valid Token")
            _ = try await client.submit(app, summary: "改进构建界面", requestID: submitID, connection: submitConnection, serviceToken: token)
        }
        precondition(BuildServiceToken.normalized(" \r\n\t").isEmpty && BuildServiceToken.validationMessage("") == nil,
                     "Clearing a saved Token must remain possible")
        let acceptedID = UUID()
        let acceptedKey = acceptedID.uuidString.lowercased()
        let acceptedTask = #"{"id":"ID","submissionId":"KEY","target":"Reader","createdAt":"2026-12-08T05:00:00Z","summary":"异步构建","state":"queued","stages":{"prepare":"pending"}}"#
            .replacingOccurrences(of: "ID", with: acceptedKey.replacingOccurrences(of: "-", with: ""))
            .replacingOccurrences(of: "KEY", with: acceptedKey)
        BuildCenterMockProtocol.handler = { _ in (202, Data((#"{"bundleId":"me.example.reader","task":TASK}"#.replacingOccurrences(of: "TASK", with: acceptedTask)).utf8)) }
        let accepted = try await client.submit(app, summary: "异步构建", requestID: acceptedID, connection: submitConnection)
        precondition(accepted.task.statusText == "已受理" && accepted.task.isPendingSubmission)
        let decoder = JSONDecoder(); decoder.dateDecodingStrategy = .iso8601
        let preparing = try decoder.decode(ServiceBuildTask.self, from: Data(acceptedTask
            .replacingOccurrences(of: #""state":"queued""#, with: #""state":"running","currentStage":"prepare""#).utf8))
        precondition(preparing.statusText == "准备中" && preparing.representsSameBuild(as: accepted.task))
        let engineTask = try decoder.decode(ServiceBuildTask.self, from: Data(acceptedTask
            .replacingOccurrences(of: #""id":"\#(accepted.task.id)""#, with: #""id":"actual-engine-task""#)
            .replacingOccurrences(of: #""state":"queued""#, with: #""state":"succeeded""#).utf8))
        precondition(!engineTask.isPendingSubmission && engineTask.representsSameBuild(as: accepted.task))
        let pendingSnapshot = ServiceBuildSnapshot(appId: app.serviceAppID, bundleId: app.bundleID, stale: true,
            updatedAt: .distantPast, active: [accepted.task], history: [], hostUsage: nil)
        precondition(pendingSnapshot.shouldPoll && BuildCenterSourceState(local: pendingSnapshot).hasActiveBuilds,
                     "Accepted requests must keep polling while the engine snapshot catches up")
        let failedRequest = try decoder.decode(ServiceBuildTask.self, from: Data(acceptedTask
            .replacingOccurrences(of: #""state":"queued""#, with: #""state":"failed","statusDetail":"构建准备失败""#).utf8))
        precondition(failedRequest.statusDetail == "构建准备失败" && failedRequest.representsSameBuild(as: accepted.task))
        BuildCenterMockProtocol.handler = { _ in preconditionFailure("Invalid build submission made a network request") }
        for token in ["fixture token", "fixture\ntoken", "fixture\ttoken", "fixture\u{3000}token"] {
            precondition(BuildServiceToken.validationMessage(token) != nil, "Invalid Token must have a visible validation reason")
            do {
                _ = try await client.submit(app, summary: "摘要", requestID: submitID, connection: submitConnection, serviceToken: token)
                preconditionFailure("Sent a Token with internal whitespace")
            } catch let error as BuildServiceSubmissionFailure {
                precondition(error.message == BuildServiceToken.validationMessage(token))
            }
        }
        for summary in ["", " \n", String(repeating: "字", count: 301)] {
            do { _ = try await client.submit(app, summary: summary, requestID: submitID, connection: submitConnection); preconditionFailure("Accepted invalid summary") }
            catch is BuildServiceSubmissionFailure {}
        }
        do { _ = try await client.submit(app, summary: "摘要", requestID: submitID, connection: connection); preconditionFailure("Submitted without trigger URL") }
        catch is BuildServiceSubmissionFailure {}
        for status in [302, 401, 403, 404, 409, 429, 500] {
            var attempts = 0
            BuildCenterMockProtocol.handler = { _ in attempts += 1; return (status, Data()) }
            do { _ = try await client.submit(app, summary: "摘要", requestID: submitID, connection: submitConnection); preconditionFailure("Accepted rejected submission") }
            catch is BuildServiceSubmissionFailure {}
            precondition(attempts == 1, "A write request was retried automatically")
        }
        var lostResponseAttempts = 0
        BuildCenterMockProtocol.handler = { _ in lostResponseAttempts += 1; throw URLError(.timedOut) }
        do { _ = try await client.submit(app, summary: "摘要", requestID: submitID, connection: submitConnection); preconditionFailure("Accepted uncertain submission") }
        catch is BuildServiceSubmissionFailure {}
        precondition(lostResponseAttempts == 1)
        BuildCenterMockProtocol.handler = { _ in (202, Data(#"{"bundleId":"me.example.unrelated","task":{"id":"other","target":"Other","createdAt":"2026-12-05T03:00:00Z","summary":"摘要","state":"queued","stages":{}}}"#.utf8)) }
        do { _ = try await client.submit(app, summary: "摘要", requestID: submitID, connection: submitConnection); preconditionFailure("Accepted another app's submitted task") }
        catch is BuildServiceSubmissionFailure {}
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
        precondition(first.releaseBaseURL?.absoluteString == "https://build.example.com/ios/reader/")
        let publicationHandler = BuildCenterMockProtocol.handler
        var dualSource = app
        dualSource.githubEnabled = true
        dualSource.githubRepository = "example/reader"
        let recent = snapshot.replacingOccurrences(of: "2026-12-04T06:00:00Z", with: ISO8601DateFormatter().string(from: .now))
        BuildCenterMockProtocol.handler = { request in
            precondition(request.url?.host == "build.example.com", "A service refresh must not contact GitHub")
            if request.url?.lastPathComponent == "build-status.json" { return (200, json(recent)) }
            return try publicationHandler(request)
        }
        for slowPath in ["latest.json", "build-status.json"] {
            let gate = ResponseGate()
            HTTPTransport.beforeRequest = { request in
                if request.url?.lastPathComponent == slowPath { try await gate.wait() }
            }
            let combined = await client.fetch(dualSource, source: .service, previous: .init(),
                                              connection: connection, preferLocal: false) { partial in
                precondition((partial.local != nil) == (slowPath == "latest.json"))
                precondition((partial.release != nil) == (slowPath == "build-status.json"))
                precondition(partial.githubBuilds == nil && partial.checkedAt == nil)
                await gate.open()
            }
            HTTPTransport.beforeRequest = nil
            precondition(combined.local != nil && combined.release != nil && combined.checkedAt != nil)
        }
        var capturedHosts: [String] = []
        let capturedRequestsLock = NSLock()
        BuildCenterMockProtocol.handler = { request in
            capturedRequestsLock.lock(); defer { capturedRequestsLock.unlock() }
            capturedHosts.append(request.url!.host!)
            try HakoRouteTokens.publicConnections.select(secondary.id)
            return try publicationHandler(request)
        }
        let captured = await client.fetch(app, source: .service, previous: first, connection: connection, preferLocal: false)
        precondition(capturedHosts.count >= 2 && capturedHosts.allSatisfy { $0 == "build.example.com" },
                     "One refresh must keep the selected address even if selection changes while requests are in flight: \(capturedHosts)")
        precondition(captured.releaseBaseURL == first.releaseBaseURL)
        BuildCenterMockProtocol.handler = { request in
            precondition(request.url!.host == "secondary.example.com")
            if request.url!.lastPathComponent == "latest.json" { return (500, Data()) }
            return try publicationHandler(request)
        }
        let switched = await client.fetch(app, source: .service, previous: first, connection: connection, preferLocal: false)
        precondition(switched.release == nil && switched.releaseCheckedAt == nil && switched.releaseError != nil,
                     "A new entry must not display the old entry's cached release")
        precondition(switched.releaseBaseURL?.absoluteString == "https://secondary.example.com:9443/gateway/ios/reader/")
        try HakoRouteTokens.publicConnections.remove(primary.id)
        try HakoRouteTokens.publicConnections.remove(secondary.id)
        BuildCenterMockProtocol.handler = { _ in preconditionFailure("Missing public selection must not use a saved service domain") }
        let missingEntry = await client.fetch(app, source: .service, previous: first, connection: connection, preferLocal: false)
        precondition(missingEntry.release == nil && missingEntry.releaseBaseURL == nil && missingEntry.buildError != nil)
        precondition(submitConnection.buildTriggerURL == nil)
        do { _ = try await client.submit(app, summary: "摘要", requestID: submitID, connection: submitConnection); preconditionFailure("Submitted without a public entry") }
        catch is BuildServiceSubmissionFailure {}
        BuildCenterMockProtocol.handler = { request in
            precondition(request.url!.host == "build.local", "LAN reads must not depend on a public entry")
            return try publicationHandler(request)
        }
        let localOnly = await client.fetch(app, source: .service, previous: first, connection: connection, preferLocal: true)
        precondition(localOnly.local != nil && localOnly.buildError == nil && localOnly.release == nil && localOnly.releaseError != nil)
        try HakoRouteTokens.publicConnections.save(primary)
        BuildCenterMockProtocol.handler = publicationHandler
        let finishedSnapshot = snapshot.replacingOccurrences(of: "\"state\":\"failed\"", with: "\"state\":\"succeeded\",\"finishedAt\":\"2026-12-04T05:08:00Z\"")
        let completionDecoder = JSONDecoder(); completionDecoder.dateDecodingStrategy = .iso8601
        let finishedTask = try completionDecoder.decode(ServiceBuildSnapshot.self, from: json(finishedSnapshot)).history[0]
        precondition(finishedTask.finishedAt == ISO8601DateFormatter().date(from: "2026-12-04T05:08:00Z"))
        let laterFinished = try completionDecoder.decode(ServiceBuildSnapshot.self, from: json(finishedSnapshot
            .replacingOccurrences(of: "11111111111111111111111111111111", with: "22222222222222222222222222222222")
            .replacingOccurrences(of: "2026-12-04T05:00:00Z", with: "2026-12-04T04:00:00Z")
            .replacingOccurrences(of: "2026-12-04T05:08:00Z", with: "2026-12-04T05:20:00Z"))).history[0]
        let completionOrder = ServiceBuildSnapshot(appId: app.serviceAppID, bundleId: app.bundleID, stale: false,
            updatedAt: .now, active: [], history: [finishedTask, laterFinished], hostUsage: nil)
        precondition(completionOrder.lastCompletedAt == laterFinished.finishedAt, "Latest finish must not be chosen by creation order")
        precondition(first.local?.history[0].finishedAt == nil, "Missing completion time must not become creation time")
        precondition(first.buildError == nil && first.releaseError == nil && first.release?.version == "1.0.2")
        precondition(first.local?.history.first?.currentStage == "custom-phase")
        precondition(first.local?.history.first?.statusText == "失败")
        BuildCenterMockProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let offline = await client.fetch(app, source: .service, previous: first, connection: connection, preferLocal: false)
        precondition(offline.buildError != nil && offline.releaseError != nil)
        precondition(offline.buildError?.contains("GitHub") == false)
        precondition(offline.release?.version == first.release?.version && offline.local?.history.first?.id == first.local?.history.first?.id)
        precondition(offline.buildsCheckedAt == first.buildsCheckedAt && offline.releaseCheckedAt == first.releaseCheckedAt)

        func statusData(updatedAt: Date, stale: Bool) throws -> Data {
            var value = try JSONSerialization.jsonObject(with: json(snapshot)) as! [String: Any]
            value["updatedAt"] = ISO8601DateFormatter().string(from: updatedAt)
            value["stale"] = stale
            return try JSONSerialization.data(withJSONObject: value)
        }
        let freshStatus = try statusData(updatedAt: .now, stale: false)
        let agedStatus = try statusData(updatedAt: .now.addingTimeInterval(-120), stale: false)
        let markedStaleStatus = try statusData(updatedAt: .now, stale: true)
        for cachedStatus in [agedStatus, markedStaleStatus] {
            var statusReads = 0
            BuildCenterMockProtocol.handler = { request in
                if request.url!.lastPathComponent != "build-status.json" { return (404, Data()) }
                statusReads += 1
                return (200, statusReads == 1 ? cachedStatus : freshStatus)
            }
            let refreshed = await client.fetch(app, source: .service, previous: .init(), connection: connection, preferLocal: false)
            precondition(statusReads == 2 && refreshed.local?.isStale == false && refreshed.buildError == nil,
                         "Opening the page must follow an expired cache with a fresh read without manual refresh")
        }
        var statusReads = 0
        BuildCenterMockProtocol.handler = { request in
            if request.url!.lastPathComponent != "build-status.json" { return (404, Data()) }
            statusReads += 1
            return (200, freshStatus)
        }
        let fresh = await client.fetch(app, source: .service, previous: .init(), connection: connection, preferLocal: false)
        precondition(statusReads == 1 && fresh.local?.isStale == false, "Fresh results must not trigger redundant reads")
        statusReads = 0
        BuildCenterMockProtocol.handler = { request in
            if request.url!.lastPathComponent != "build-status.json" { return (404, Data()) }
            statusReads += 1
            return (200, agedStatus)
        }
        let stillStale = await client.fetch(app, source: .service, previous: .init(), connection: connection, preferLocal: false)
        precondition(statusReads == 3 && stillStale.local?.isStale == true,
                     "A service that remains stale must not spin indefinitely or be shown as current")
        statusReads = 0
        BuildCenterMockProtocol.handler = { request in
            if request.url!.lastPathComponent != "build-status.json" { return (404, Data()) }
            statusReads += 1
            if statusReads > 1 { throw URLError(.notConnectedToInternet) }
            return (200, agedStatus)
        }
        let retryFailed = await client.fetch(app, source: .service, previous: .init(), connection: connection, preferLocal: false)
        precondition(statusReads == 2 && retryFailed.local?.history.first?.id == first.local?.history.first?.id && retryFailed.buildError != nil,
                     "A failed recheck must retain the real cached snapshot and report the error")
        statusReads = 0
        BuildCenterMockProtocol.handler = { request in
            if request.url!.lastPathComponent != "build-status.json" { return (404, Data()) }
            statusReads += 1
            return (200, agedStatus)
        }
        let cancelRefresh = BuildCenterClient(session: client.session, waitForStatusRefresh: { throw CancellationError() })
        let cancelledRefresh = await cancelRefresh.fetch(app, source: .service, previous: fresh, connection: connection, preferLocal: false)
        precondition(statusReads == 1 && cancelledRefresh.local?.updatedAt == fresh.local?.updatedAt && cancelledRefresh.buildError == nil,
                     "Leaving the page must cancel a pending recheck without replacing its previous progress")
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
            if request.url!.lastPathComponent == "jobs" {
                precondition(request.url!.path.contains("/attempts/2/"))
                return (200, json(#"{"jobs":[{"id":1,"name":"Build","status":"completed","conclusion":"success","completed_at":"2026-12-04T05:10:00Z"},{"id":2,"name":"Publish","status":"completed","conclusion":"success","completed_at":"2026-12-04T05:15:00Z"}]}"#))
            }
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
        let latestCompleted = allBuilds.githubBuilds!.first { $0.workflow.name == "Hako" }!.runs![0]
        precondition(latestCompleted.completedAt == ISO8601DateFormatter().date(from: "2026-12-04T05:15:00Z"))
        let completedHandler = BuildCenterMockProtocol.handler
        BuildCenterMockProtocol.handler = { request in
            precondition(request.url!.lastPathComponent != "jobs", "A completed run must reuse its cached completion time")
            return try completedHandler(request)
        }
        let completedAgain = await client.fetch(hako, source: .github, previous: allBuilds, connection: connection, preferLocal: false)
        precondition(completedAgain.githubBuilds!.first { $0.workflow.name == "Hako" }!.runs![0].completedAt == latestCompleted.completedAt)
        BuildCenterMockProtocol.handler = { request in
            if request.url!.lastPathComponent == "jobs" { return (503, Data()) }
            return try completedHandler(request)
        }
        let missingCompletion = await client.fetch(hako, source: .github, previous: .init(), connection: connection, preferLocal: false)
        precondition(missingCompletion.buildError == nil && missingCompletion.githubBuilds!.allSatisfy { $0.error == nil && $0.runs?.first?.completedAt == nil })
        BuildCenterMockProtocol.handler = { request in
            if request.url!.lastPathComponent == "jobs" {
                precondition(request.url!.path.contains("/attempts/3/"), "Completion must come from the matching rerun attempt")
                return (200, json(#"{"jobs":[{"id":5,"name":"Build","status":"completed","conclusion":"success","completed_at":"2026-12-04T06:30:00Z"}]}"#))
            }
            let (status, data) = try completedHandler(request)
            let updated = String(data: data, encoding: .utf8)!.replacingOccurrences(of: "\"run_attempt\":2", with: "\"run_attempt\":3")
            return (status, Data(updated.utf8))
        }
        let rerunCompleted = await client.fetch(hako, source: .github, previous: allBuilds, connection: connection, preferLocal: false)
        precondition(rerunCompleted.githubBuilds!.first { $0.workflow.name == "Hako" }!.runs![0].completedAt == ISO8601DateFormatter().date(from: "2026-12-04T06:30:00Z"))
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
        BuildCenterMockProtocol.handler = { request in
            let page = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!.first { $0.name == "page" }!.value!
            let count = page == "1" ? 100 : 1
            let time = page == "1" ? "2026-12-04T05:10:00Z" : "2026-12-04T06:45:00Z"
            let jobs: [[String: Any]] = (0..<count).map { ["id": $0, "name": "Job \($0)", "status": "completed", "conclusion": "success", "completed_at": time] }
            return (200, try JSONSerialization.data(withJSONObject: ["jobs": jobs]))
        }
        let pagedJobs = try await client.github(hako).jobs(for: latestCompleted)
        precondition(pagedJobs.count == 101 && pagedJobs.compactMap(\.completedAt).max() == ISO8601DateFormatter().date(from: "2026-12-04T06:45:00Z"))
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
                let verified = try await client.notificationDestination(candidate, applications: [.hako, app], connection: connection, preferLocal: preferLocal)
                precondition(verified.application.id == app.id && verified.task.id == notice.taskID, "Verified tasks must open independently of the notification URL")
            }
        }
        let untracked = try await client.notificationDestination(alias, applications: [.hako], connection: connection, preferLocal: true)
        precondition(untracked.application.serviceAppID == "reader" && untracked.application.bundleID == "me.example.reader")
        BuildCenterMockProtocol.handler = { _ in preconditionFailure("Invalid notification identity made a network request") }
        var wrongIdentity = aliasInfo; wrongIdentity["bundleId"] = "me.example.wrong"
        do {
            _ = try await client.notificationDestination(BuildCenterNotice(wrongIdentity)!, applications: [app], connection: connection, preferLocal: false)
            preconditionFailure("Accepted another application's notification")
        } catch is HakoError {}
        do {
            _ = try await client.notificationDestination(alias, applications: [app], connection: emptyConnection, preferLocal: false)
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
                    _ = try await client.notificationDestination(candidate, applications: [app], connection: connection, preferLocal: false)
                    preconditionFailure("Accepted an unverified service or task")
                } catch is HakoError {}
            }
        }
        func noticeSnapshot(containsTask: Bool, updatedAt: Date, stale: Bool) throws -> Data {
            var value = try JSONSerialization.jsonObject(with: json(snapshot)) as! [String: Any]
            value["updatedAt"] = ISO8601DateFormatter().string(from: updatedAt)
            value["stale"] = stale
            if !containsTask { value["history"] = [] }
            return try JSONSerialization.data(withJSONObject: value)
        }
        let previousUpdate = Date.now.addingTimeInterval(-120)
        let missingOld = try noticeSnapshot(containsTask: false, updatedAt: previousUpdate, stale: false)
        let missingRecent = try noticeSnapshot(containsTask: false, updatedAt: .now, stale: false)
        let missingMarkedStale = try noticeSnapshot(containsTask: false, updatedAt: .now, stale: true)
        for unchanged in [missingOld, missingRecent, missingMarkedStale] {
            var requests = 0
            BuildCenterMockProtocol.handler = { _ in requests += 1; return (200, unchanged) }
            do {
                _ = try await client.notificationDestination(alias, applications: [app], connection: connection, preferLocal: false)
                preconditionFailure("Unchanged status was treated as authoritative absence")
            } catch let error as HakoError {
                precondition(requests == 3 && error.message.contains("尚未更新"))
                precondition(!error.message.contains("过期") && !error.message.contains("不存在") && !error.message.contains("其他服务"))
            }
        }
        for stillUnconfirmed in [try noticeSnapshot(containsTask: false, updatedAt: Date.now.addingTimeInterval(1), stale: true),
                                 try noticeSnapshot(containsTask: false, updatedAt: Date.now.addingTimeInterval(-60), stale: false)] {
            var requests = 0
            BuildCenterMockProtocol.handler = { _ in requests += 1; return (200, requests == 1 ? missingOld : stillUnconfirmed) }
            do {
                _ = try await client.notificationDestination(alias, applications: [app], connection: connection, preferLocal: false)
                preconditionFailure("An advanced but stale status was treated as authoritative absence")
            } catch let error as HakoError { precondition(requests == 3 && error.message.contains("尚未更新")) }
        }
        var requests = 0
        let found = try noticeSnapshot(containsTask: true, updatedAt: .now, stale: false)
        BuildCenterMockProtocol.handler = { _ in requests += 1; return (200, requests == 1 ? missingOld : found) }
        let recovered = try await client.notificationDestination(alias, applications: [app], connection: connection, preferLocal: false)
        precondition(requests == 2 && recovered.task.id == notice.taskID && recovered.task.state == "failed",
                     "A delayed status update must return the verified task for navigation")
        requests = 0
        BuildCenterMockProtocol.handler = { _ in
            requests += 1
            return (200, requests == 1 ? missingOld : try noticeSnapshot(containsTask: false, updatedAt: Date.now.addingTimeInterval(1), stale: false))
        }
        do {
            _ = try await client.notificationDestination(alias, applications: [app], connection: connection, preferLocal: false)
            preconditionFailure("Freshly confirmed missing task was accepted")
        } catch let error as HakoError {
            precondition(requests == 2 && error.message.contains("刷新后的最近构建记录"))
            precondition(!error.message.contains("不存在") && !error.message.contains("其他服务"))
        }
        requests = 0
        BuildCenterMockProtocol.handler = { _ in
            requests += 1
            if requests > 1 { throw URLError(.notConnectedToInternet) }
            return (200, missingOld)
        }
        do {
            _ = try await client.notificationDestination(alias, applications: [app], connection: connection, preferLocal: false)
            preconditionFailure("A failed refresh was treated as authoritative absence")
        } catch let error as HakoError { precondition(requests == 2 && error.message.contains("最新构建状态") && !error.message.contains("过期")) }
        requests = 0
        BuildCenterMockProtocol.handler = { _ in requests += 1; return (200, missingOld) }
        let cancelling = BuildCenterClient(session: client.session, waitForNotificationRefresh: { throw CancellationError() })
        do {
            _ = try await cancelling.notificationDestination(alias, applications: [app], connection: connection, preferLocal: false)
            preconditionFailure("Notification verification ignored cancellation")
        } catch is CancellationError { precondition(requests == 1) }
        requests = 0
        let staleKnown = try noticeSnapshot(containsTask: true, updatedAt: previousUpdate, stale: true)
        BuildCenterMockProtocol.handler = { _ in requests += 1; return (200, staleKnown) }
        let known = try await client.notificationDestination(alias, applications: [app], connection: connection, preferLocal: false)
        precondition(requests == 1 && known.task.id == notice.taskID, "A known task must not become missing just because its progress is stale")
        BuildCenterMockProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        do {
            _ = try await client.notificationDestination(alias, applications: [app], connection: connection, preferLocal: false)
            preconditionFailure("Accepted an unreachable service")
        } catch let error as HakoError { precondition(error.message.contains("连接") && !error.message.contains("尚未配置")) }
        print("PASS: shared build submission endpoint, Bundle ID routing, summary validation, dedicated service credentials, write idempotency identity, no automatic retries, built-in protection, source isolation, releases, GitHub workflows and notification task verification")
    }
}
