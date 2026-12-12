import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class AgentPanelProtocol: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (Int, String))?
    static func respond(_ handler: @escaping (URLRequest) throws -> (Int, String)) {
        lock.lock(); defer { lock.unlock() }; self.handler = handler
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            Self.lock.lock()
            let result: Result<(Int, String), Error>
            do { result = .success(try Self.handler!(request)) } catch { result = .failure(error) }
            Self.lock.unlock()
            let (status, text) = try result.get()
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(text.utf8))
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}

    static func body(_ request: URLRequest) throws -> Data {
        if let data = request.httpBody { return data }
        // URLSession can deliver the request body as a stream to URLProtocol.
        guard let stream = request.httpBodyStream else { throw CocoaError(.fileReadUnknown) }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count < 0 { throw stream.streamError ?? CocoaError(.fileReadUnknown) }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
}

@main
struct QinglongAgentTests {
    @MainActor
    static func main() async throws {
        try RouteTokenFixture.install(publicAddress: "https://panel.example.com")
        try readsStreamedRequestBodies()
        try rejectsUnsupportedAndIncompleteOperations()
        try subscriptionPayloadsRespectFileAndRepositoryModes()
        try await singleFileSubscriptionWritesOnlyAfterConfirmation()
        try metadataHidesSecrets()
        try redactionPreservesPathsAndPublicIdentifiers()
        try subscriptionDetailsProvideSafeConfigurationAndReadingGuidance()
        try conversationsAreIsolatedAndRetainCommitMarker()
        try confirmedCardsRetainReplyAndDetails()
        try cardTransitionsNeverReplayOperations()
        try await submissionRechecksTaskAndRetainsHiddenFields()
        try await changedResourceNeverWrites()
        try await changedFileNeverWrites()
        try await connectionChangeNeverWrites()
        try await runningTaskNeverRunsAgain()
        try await uncertainWriteIsNotRetried()
        try await missingCreatedIDDoesNotRepeatCreate()
        try draftInputsAndCallsPersistIndependently()
        try draftEditingKeepsTargetAndUnchangedFields()
        try activeDraftRestoresWithoutReplayingSubmission()
        try await toolRecordsRetainEveryAttemptAndRedactCredentials()
        try await cancelledToolKeepsItsRecord()
        streamingRepliesRetainContentAcrossRetries()
        try await editedDraftWritesOnlyAfterConfirmation()
        try assertAssistantFileRoundTrip(QinglongAgentConversationFile(url: URL(fileURLWithPath: "Tests/Fixtures/qinglong-assistant.plist")))
        toolFollowUpsRequireTheSameTarget()
        print("Qinglong assistant tests passed (26 groups)")
    }

    static func readsStreamedRequestBodies() throws {
        let data = try JSONSerialization.data(withJSONObject: ["content": String(repeating: "任务正文", count: 2048)])
        var request = URLRequest(url: URL(string: "https://panel.test/open/scripts")!)
        request.httpBody = data
        let direct = try AgentPanelProtocol.body(request)
        precondition(direct == data)
        request.httpBody = nil
        request.httpBodyStream = InputStream(data: data)
        let streamed = try AgentPanelProtocol.body(request)
        precondition(streamed == data, "The mock must inspect the complete streamed body on macOS and Linux")
    }

    static func toolFollowUpsRequireTheSameTarget() {
        func record(_ name: String, missing: Bool) -> QinglongAgentToolCall {
            var fields = ["name": name, "command": "task check.js"]
            if !missing { fields["schedule"] = "0 2 * * *" }
            var value = QinglongAgentToolCall(call: .init(id: "same", name: "propose_change", arguments: ["resource": "crons", "operation": "create", "fields": fields]), panelName: "面板")
            value.finish(result: missing ? #"{"status":"needs_clarification","missing":["Cron"]}"#
                         : #"{"status":"pending_user_confirmation","summary":"新建任务"}"#, elapsed: 0.1)
            return value
        }
        let pending = record("任务一", missing: true), complete = record("任务一", missing: false), other = record("任务二", missing: false)
        let records = [pending.id: pending, complete.id: complete, other.id: other]
        precondition(AssistantToolFollowUp.resolved(timeline: [.init(id: pending.id), .init(id: other.id)], records: records).isEmpty)
        precondition(AssistantToolFollowUp.resolved(timeline: [.init(id: pending.id), .init(id: other.id), .init(id: complete.id)], records: records) == [pending.id: complete.id])
        precondition(pending.statusTitle == "参数待完善" && pending.outputs.first?.value == "Cron")
    }

    static func rejects(_ action: () throws -> Void) {
        do { try action(); preconditionFailure("Expected rejection") } catch {}
    }
    static func draftInputsAndCallsPersistIndependently() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = QinglongAgentConversationFile(url: directory.appendingPathComponent("one.plist"))
        let other = QinglongAgentConversationFile(url: directory.appendingPathComponent("two.plist"))
        let draft = proposal(try action(), item: try item(task))
        var record = QinglongAgentToolCall(call: .init(id: "one", name: "list_resources", arguments: ["resource": "crons"]), panelName: "面板一")
        record.finish(result: "{\"total\":0,\"items\":[]}", elapsed: 0.25)
        try file.save(.init(messages: [.init(text: "先核对", isUser: false), record.message], history: Data("[]".utf8),
                            modelKey: "one", format: .openAI, proposal: draft, commitStarted: false))
        let original = try Data(contentsOf: file.url)
        let composer = AssistantComposerDraft(text: "还没发送的补充", attachments: [.init(photoIdentifier: "photo", data: Data([1, 2, 3]))])
        try file.saveComposerDraft(composer); try file.saveToolCalls([record])
        let unchanged = try Data(contentsOf: file.url)
        let restoredComposer = try file.loadComposerDraft(), restoredTools = try file.loadToolCalls()
        precondition(original == unchanged && restoredComposer == composer && restoredTools == [record])
        let isolatedComposer = try other.loadComposerDraft(), isolatedTools = try other.loadToolCalls()
        precondition(isolatedComposer.isEmpty && isolatedTools.isEmpty)
        let saved = try file.load()!
        precondition(saved.proposal?.id == draft.id && saved.messages.map(\.id).last == record.id)
        try file.remove()
        let removed = try file.load(), emptyDraft = try file.loadComposerDraft(), emptyTools = try file.loadToolCalls()
        precondition(removed == nil && emptyDraft.isEmpty && emptyTools.isEmpty)
    }
    static func draftEditingKeepsTargetAndUnchangedFields() throws {
        let draft = proposal(try action(fields: ["name": "草稿名称"]), item: try item(task))
        var values = draft.editingFields
        values["schedule"] = "0 3 * * *"
        let edited = try draft.revising(fields: values, enabled: draft.editingEnabled)
        precondition(edited.id == draft.id && edited.item == draft.item && edited.revision == draft.revision)
        precondition(edited.action.fields == ["name": "草稿名称", "schedule": "0 3 * * *"])
        precondition(edited.editingFields["command"] == "task check.js" && edited.action.enabled == nil)
        var operation = QinglongAgentConversation.Operation(proposal: draft, panelName: "面板")
        precondition(operation.revise(edited) && operation.proposal.action.fields == edited.action.fields)
        precondition(operation.finish(.superseded, result: "新草稿已生成") && !operation.revise(edited) && !operation.begin())
        let initial = try action("envs", "create", id: nil, fields: ["name": "COOKIE", "value": "new-private-value", "remarks": "备注"])
        let correction = try action("envs", "create", id: nil, fields: ["remarks": "更正备注"]).mergingDraft(initial)
        precondition(correction.fields["value"] == "new-private-value" && correction.fields["remarks"] == "更正备注")
        let context = try QinglongAgentConversation.draftContext(proposal(correction, item: nil))
        precondition(context.contains("draft_id") && context.contains("更正备注") && !context.contains("new-private-value"))
        let missing = try action("crons", "create", id: nil, fields: [:]).missing(item: nil)
        precondition(missing == ["执行命令", "Cron 表达式"])
        rejects { _ = try action(fields: ["enabled": "perhaps"]) }
        let remove = proposal(try action("crons", "delete", fields: [:]), item: try item(task))
        rejects { _ = try remove.revising(fields: [:], enabled: true) }
    }
    static func activeDraftRestoresWithoutReplayingSubmission() throws {
        let draft = proposal(try action(), item: try item(task))
        let ticket = UUID()
        let active = draft.restored(revision: ticket, connectionID: draft.connectionID)!
        precondition(active.id == draft.id && active.revision == ticket && active.action.fields == draft.action.fields)
        precondition(draft.restored(revision: ticket, connectionID: "different-panel") == nil)
        var pending = QinglongAgentConversation.Operation(proposal: draft, panelName: "面板")
        pending.restore(active: active)
        precondition(pending.state == .pending && pending.proposal.revision == ticket)
        precondition(pending.begin())
        pending.restore(active: active)
        precondition(pending.state == .unverified && !pending.begin())
        var accepted = QinglongAgentConversation.Operation(proposal: draft, panelName: "面板")
        precondition(accepted.begin() && accepted.finish(.accepted, result: "已接受"))
        accepted.restore(active: active)
        precondition(accepted.state == .accepted && !accepted.begin())
    }
    @MainActor static func toolRecordsRetainEveryAttemptAndRedactCredentials() async throws {
        var connection = QinglongConnection()
        connection.name = "面板"; connection.clientID = "private-client-id"; connection.clientSecret = "secret-credential"
        let call = LanguageModelCall(id: "same-id", name: "read_resource", arguments: ["resource": "scripts", "id": "scripts:a.js", "view": "file"])
        var records: [QinglongAgentToolCall] = []
        for _ in 0..<2 {
            let result = try await QinglongAgentToolCall.perform(call, connection: connection, update: { records.append($0) }) {
                precondition(records.last?.state == .running)
                return "{\"content\":\"secret-credential\",\"totalCharacters\":17}"
            }
            precondition(!result.contains("secret-credential") && records.last?.result == result)
        }
        precondition(records.count == 4 && records[0].id != records[2].id && records[0].id == records[1].id)
        precondition(records[1].state == .succeeded && records[1].elapsed! >= 0)
        let missing = try await QinglongAgentToolCall.perform(call, connection: connection, update: { records.append($0) }) {
            throw QinglongAgentClarification(missing: ["执行命令", "Cron 表达式"])
        }
        precondition(records.last?.state == .needsClarification && missing.contains("Cron") && records.last?.outputs.first?.value.contains("执行命令") == true)
        _ = try await QinglongAgentToolCall.perform(call, connection: connection, update: { records.append($0) }) {
            throw QinglongFailure(message: "secret-credential 查询失败")
        }
        precondition(records.last?.state == .failed && records.last?.result?.contains("secret-credential") == false)
        let bad = LanguageModelCall(id: "bad", name: "list_resources", arguments: nil, rawArguments: "{\"resource\":")
        _ = try await QinglongAgentToolCall.perform(bad, connection: connection, update: { records.append($0) }) { throw QinglongAgentTools.invalid() }
        precondition(records.last?.arguments == bad.rawArguments && records.last?.state == .failed)
        _ = try await QinglongAgentToolCall.perform(call, connection: connection, update: { records.append($0) }) {
            "{\"status\":\"pending_user_confirmation\",\"summary\":\"修改任务\"}"
        }
        precondition(records.last?.outputs.last?.value.contains("尚未提交") == true)
        precondition(records[0].restored().state == .interrupted && records[0].restored().elapsed == nil)
    }
    @MainActor static func cancelledToolKeepsItsRecord() async throws {
        let call = LanguageModelCall(id: "cancel", name: "list_resources", arguments: ["resource": "crons"])
        var records: [QinglongAgentToolCall] = []
        let (ready, continuation) = AsyncStream<Void>.makeStream()
        let running = Task {
            try await QinglongAgentToolCall.perform(call, connection: .init(), update: { records.append($0) }) {
                continuation.yield(()); continuation.finish()
                try await Task.sleep(for: .seconds(30))
                return "{}"
            }
        }
        for await _ in ready { break }
        running.cancel()
        do { _ = try await running.value; preconditionFailure("Cancelled call completed") } catch is CancellationError {}
        precondition(records.count == 2 && records.last?.state == .cancelled && records.last?.result == nil)
    }
    static func streamingRepliesRetainContentAcrossRetries() {
        var stream = QinglongAgentStream()
        let firstID = stream.id
        stream.beginResponse(continuing: false)
        stream.receive(.init(text: "<p>先核对任务</p>", thinking: "核对目标"))
        precondition(stream.progressTitle(.waitingForResponse).contains("请求已发送"))
        _ = stream.progressTitle(.retrying(1))
        stream.receive(.init())
        precondition(stream.text.contains("核对任务") && stream.thinking.contains("核对目标"))
        stream.receive(.init(text: "<p>任务已查到</p>", thinking: "检查结果"))
        stream.finishResponse("<p>任务已查到</p>")
        let saved = stream.message(incomplete: false)!
        precondition(saved.id == firstID && saved.html?.fragment.contains("任务已查到") == true)
        let next = QinglongAgentStream()
        precondition(next.id != saved.id && saved.html?.fragment.contains("任务已查到") == true)
    }
    @MainActor static func editedDraftWritesOnlyAfterConfirmation() async throws {
        var writes: [String] = []
        let panel = try client { request in
            if request.httpMethod == "GET" { return (200, "{\"code\":200,\"data\":[" + task + "]}") }
            writes.append(request.url!.path)
            if request.url!.path == "/open/crons" {
                let body = try JSONDecoder().decode(QinglongJSON.self, from: AgentPanelProtocol.body(request))
                precondition(body["schedule"].text == "0 4 * * *" && body["task_before"].text == "private hook")
                precondition(body["enabled"] == .null)
                return (200, "{\"code\":200,\"data\":" + task + "}")
            }
            precondition(request.url!.path == "/open/crons/disable")
            return (200, "{\"code\":200}")
        }
        let draft = proposal(try action(), item: try item(task))
        var fields = draft.editingFields; fields["schedule"] = "0 4 * * *"
        let edited = try draft.revising(fields: fields, enabled: false)
        precondition(writes.isEmpty && edited.action.enabled == false)
        try await edited.submit(using: panel, ensureSession: {})
        precondition(writes == ["/open/crons", "/open/crons/disable"])
    }
    static func action(_ resource: String = "crons", _ operation: String = "update", id: String? = "crons:1", fields: [String: String] = ["name": "新名称"]) throws -> QinglongAgentAction {
        var args: [String: Any] = ["resource": resource, "operation": operation, "fields": fields]
        if let id { args["id"] = id }
        return try .init(args)
    }
    static func item(_ raw: String, resource: QinglongResource = .tasks) throws -> QinglongItem {
        .init(resource: resource, raw: try JSONDecoder().decode(QinglongJSON.self, from: Data(raw.utf8)))
    }
    static let task = #"{"id":1,"name":"每日检查","command":"task check.js","schedule":"0 2 * * *","status":1,"task_before":"private hook","labels":["keep"]}"#
    static func rejectsUnsupportedAndIncompleteOperations() throws {
        rejects { _ = try action("logs", "delete", id: "logs:a.log", fields: [:]) }
        rejects { _ = try action("dependencies", "run", fields: [:]) }
        rejects { _ = try action("configs", "create", id: nil, fields: ["content": "x"]) }
        rejects { _ = try action(fields: ["Authorization": "steal"]) }
        rejects { _ = try action(id: nil) }
        rejects { _ = try QinglongAgentAction(["resource": "crons", "operation": "run", "id": 1]) }
        rejects { _ = try QinglongAgentAction(["resource": "crons", "operation": "run", "id": "crons:1", "endpoint": "/admin"]) }
        rejects { try action("scripts", "create", id: nil, fields: ["filename": "../bad.js", "content": "x"]).validate(item: nil) }
        rejects { try action("crons", "create", id: nil, fields: ["name": "缺少命令"]).validate(item: nil) }
        rejects { try action("subscriptions", "create", id: nil, fields: ["url": "https://example.test/r", "alias": "repo"]).validate(item: nil) }
        rejects { _ = try QinglongAgentTools.integer(["offset": true], "offset", default: 0, range: 0...50) }
        rejects { _ = try QinglongAgentTools.integer(["offset": 1.5], "offset", default: 0, range: 0...50) }
        let original = try item(task)
        try action().validate(item: original)
        try action("scripts", "create", id: nil, fields: ["filename": "empty.js", "content": ""]).validate(item: nil)
    }
    static func metadataHidesSecrets() throws {
        let environment = try item(#"{"id":2,"name":"COOKIE","value":"secret-cookie","remarks":"账户一","status":0}"#, resource: .envs)
        let subscription = try item(#"{"id":3,"name":"仓库","url":"https://user:secret@example.test/r","sub_before":"private hook"}"#, resource: .subscriptions)
        let text = try QinglongAgentTools.json([QinglongAgentTools.row(environment), QinglongAgentTools.row(subscription)])
        precondition(!text.contains("secret") && !text.contains("private hook") && text.contains("COOKIE"))
        var connection = QinglongConnection()
        connection.clientID = "client-abc"; connection.clientSecret = "secret/with\"quote"
        connection.headers = [.init(name: "X-App-Token", value: "header-secret")]
        let result = try QinglongAgentTools.redact(QinglongAgentTools.json(["content": "client-abc secret/with\"quote header-secret"]), connection: connection)
        let parsed = try JSONSerialization.jsonObject(with: Data(result.utf8)) as! [String: String]
        precondition(!parsed["content"]!.contains("secret") && parsed["content"]!.contains("client-abc"))
    }

    static func redactionPreservesPathsAndPublicIdentifiers() throws {
        var connection = QinglongConnection()
        connection.clientID = "hako"; connection.clientSecret = "fixture/secret\"value"
        connection.headers = [.init(name: "X-App-Id", value: "hako"), .init(name: "X-Environment", value: "prod"),
                              .init(name: "X-App-Token", value: "fixture-public-token"),
                              .init(name: "Authorization", value: "Bearer fixture-bearer-token")]
        connection.localHeaders = [.init(name: "X-Api-Key", value: "fixture-local-key")]
        let path = "stacklix_hako_master/integrations/hako/hako_finance_monitor.py"
        let command = "task " + path
        let result = try QinglongAgentTools.redact(QinglongAgentTools.json([
            "path": path, "command": command, "name": "hako", "id": "scripts:" + path,
            "directory": "integrations/hako", "otherPath": "scripts/prod/token_monitor.py",
            "content": "fixture/secret\"value fixture-public-token fixture-bearer-token fixture-local-key"
        ]), connection: connection)
        let parsed = try JSONSerialization.jsonObject(with: Data(result.utf8)) as! [String: String]
        precondition(parsed["path"] == path && parsed["command"] == command && parsed["id"] == "scripts:" + path)
        precondition(parsed["name"] == "hako" && parsed["directory"] == "integrations/hako")
        precondition(parsed["otherPath"] == "scripts/prod/token_monitor.py")
        for secret in [connection.clientSecret, "fixture-public-token", "fixture-bearer-token", "fixture-local-key"] {
            precondition(!parsed["content"]!.contains(secret))
            let plain = try QinglongAgentTools.redact("echo " + secret, connection: connection)
            precondition(!plain.contains(secret), "Known secrets must also be hidden in plain text")
        }
        let secretPath = try QinglongAgentTools.redact(QinglongAgentTools.json(["path": "scripts/fixture-public-token/task.py"]), connection: connection)
        precondition(!secretPath.contains("fixture-public-token"), "Paths must not bypass protection for actual secrets")
    }

    static func subscriptionDetailsProvideSafeConfigurationAndReadingGuidance() throws {
        let publicRepo = try item(#"{"id":1,"name":"投资记账更新","type":"public-repo","url":"https://example.test/tasks.git","branch":"master","whitelist":"market.py","blacklist":"test","schedule_type":"interval","interval_schedule":{"type":"hours","value":2},"autoAddCron":1,"pull_option":{"password":"private-password"},"sub_before":"private hook","proxy":"private proxy"}"#, resource: .subscriptions)
        let result = try QinglongAgentTools.subscriptionMetadata(publicRepo)
        precondition(result["url"] as? String == "https://example.test/tasks.git")
        precondition(result["whitelist"] as? String == "market.py" && result["branch"] as? String == "master")
        precondition((result["interval_schedule"] as? [String: Any])?["value"] as? Int == 2 && result["autoAddCron"] as? Int == 1)
        let text = try QinglongAgentTools.json(result)
        precondition(!text.contains("private") && !text.contains("pull_option") && !text.contains("sub_before"))
        let publicRow = QinglongAgentTools.row(publicRepo)
        precondition(publicRow["url"] == nil, "List reads must continue to omit URLs")
        for (type, url, visible) in [
            ("file", "https://example.test/market.py", true),
            ("private-repo", "https://example.test/private.git", false),
            ("public-repo", "https://user:secret@example.test/r", false),
            ("public-repo", "https://example.test/r?token=secret", false),
            ("file", "https://example.test/r#secret", false),
            ("public-repo", "", false)
        ] {
            let entry = QinglongItem(resource: .subscriptions, raw: .fields(["id": "1", "type": type, "url": url]))
            let detail = try QinglongAgentTools.subscriptionMetadata(entry)
            precondition((detail["url"] != nil) == visible && (detail["urlUnavailableReason"] == nil) == visible)
            let safeText = try QinglongAgentTools.json(detail)
            precondition(!safeText.contains("secret"))
        }
        for resource in QinglongResource.allCases {
            for view in ["metadata", "file", "log", "outcome", "unknown"] {
                let allowed = resource == .subscriptions ? ["metadata", "log"] : resource == .tasks ? ["log", "outcome"]
                    : [.scripts, .configs, .logs].contains(resource) ? ["file"] : []
                if allowed.contains(view) {
                    let actual = try QinglongAgentTools.readView(["view": view], resource: resource)
                    precondition(actual == view)
                } else {
                    do {
                        _ = try QinglongAgentTools.readView(["view": view], resource: resource)
                        preconditionFailure("Unsupported resource/view combination must fail")
                    } catch { precondition(error.localizedDescription.contains("view=metadata")) }
                }
            }
        }
        let call = QinglongAgentToolCall(call: .init(id: "read-config", name: "read_resource", arguments: ["resource": "subscriptions", "id": publicRepo.id, "view": "metadata"]), panelName: "面板")
        precondition(call.inputs.contains { $0.label == "读取内容" && $0.value == "订阅配置" })
    }

    static func subscriptionPayloadsRespectFileAndRepositoryModes() throws {
        let url = "https://raw.githubusercontent.com/example/tasks/master/scripts/market.py"
        let fields = ["type": "file", "url": url, "alias": "market", "schedule": "0 2 * * *", "branch": "master", "whitelist": "market", "blacklist": "test"]
        let payload = try QinglongSubscription.payload(fields, item: nil)
        precondition(payload["type"].text == "file" && payload["url"].text == url && payload["schedule_type"].text == "crontab")
        precondition(["branch", "whitelist", "blacklist"].allSatisfy { payload.object[$0] == nil }, "A single file must not inherit repository filters")
        let repo = try QinglongSubscription.payload(["url": "https://github.com/example/tasks.git", "alias": "tasks", "schedule": "0 2 * * *", "branch": "master", "whitelist": "market"], item: nil)
        precondition(repo["type"].text == "public-repo" && repo["branch"].text == "master" && repo["whitelist"].text == "market")
        for bad in ["ssh://github.com/example/a.py", "https://github.com/example/tasks/blob/master/market.py", "https://github.com/example/tasks/tree/master/scripts", "not a URL"] {
            var invalid = fields; invalid["url"] = bad
            rejects { _ = try QinglongSubscription.payload(invalid, item: nil) }
        }
        var invalidType = fields; invalidType["type"] = "private-repo"
        rejects { _ = try QinglongSubscription.payload(invalidType, item: nil) }
        invalidType["type"] = "invalid"
        rejects { _ = try QinglongSubscription.payload(invalidType, item: nil) }
        let file = try item(#"{"id":8,"type":"file","name":"行情","url":"https://example.test/market.py","alias":"market","schedule_type":"interval","interval_schedule":{"type":"hours","value":2},"autoAddCron":1,"autoDelCron":0,"sub_before":"keep hook","proxy":"http://proxy.test","status":1}"#, resource: .subscriptions)
        let edited = try QinglongSubscription.payload(["name": "新名称"], item: file)
        precondition(edited["id"].int == 8 && edited["type"].text == "file" && edited["schedule_type"].text == "interval")
        precondition(edited["interval_schedule"]["value"].int == 2 && edited["sub_before"].text == "keep hook" && edited["proxy"].text == "http://proxy.test")
        precondition(edited["autoAddCron"] == .bool(true) && edited["autoDelCron"] == .bool(false))
        let draft = proposal(try action("subscriptions", "update", id: file.id, fields: ["name": "新名称"]), item: file)
        precondition(draft.editingFields["type"] == "file" && draft.editingFields["branch"] == nil && draft.editingFields["whitelist"] == nil)
        let revised = try draft.revising(fields: draft.editingFields.merging(["url": url], uniquingKeysWith: { _, new in new }), enabled: true)
        precondition(revised.action.fields["url"] == url && revised.item?.id == file.id && revised.id == draft.id)
        let privateRepo = try item(#"{"id":9,"type":"private-repo","url":"git@example.test:private/repo.git","alias":"private","pull_type":"ssh-key","pull_option":{"private_key":"test-only-key"},"schedule_type":"crontab","schedule":"0 2 * * *","sub_after":"keep after"}"#, resource: .subscriptions)
        let privateEdit = try QinglongSubscription.payload(["name": "新名称"], item: privateRepo)
        precondition(privateEdit["type"].text == "private-repo" && privateEdit["pull_option"]["private_key"].text == "test-only-key" && privateEdit["sub_after"].text == "keep after")
        rejects { _ = try QinglongSubscription.payload(["type": "file", "url": url], item: privateRepo) }
        let publicRepo = try item(#"{"id":10,"type":"public-repo","url":"https://example.test/repo.git","alias":"public","branch":"master","whitelist":"all","dependences":"helper","extensions":"py","schedule_type":"crontab","schedule":"0 2 * * *"}"#, resource: .subscriptions)
        let converted = try QinglongSubscription.payload(["type": "file", "url": url], item: publicRepo)
        precondition(converted["type"].text == "file" && converted["id"].int == 10 && converted.object["extensions"] == nil && converted.object["dependences"] == nil)
    }

    @MainActor static func singleFileSubscriptionWritesOnlyAfterConfirmation() async throws {
        var writes = 0
        let url = "https://raw.githubusercontent.com/example/tasks/master/market.py"
        let panel = try client { request in
            if request.httpMethod == "GET" { return (200, "{\"code\":200,\"data\":[]}") }
            writes += 1
            let body = try JSONDecoder().decode(QinglongJSON.self, from: AgentPanelProtocol.body(request))
            precondition(request.httpMethod == "POST" && request.url?.path == "/open/subscriptions")
            precondition(body["type"].text == "file" && body["url"].text == url && body["schedule_type"].text == "crontab")
            precondition(body.object["branch"] == nil && body.object["whitelist"] == nil)
            return (200, "{\"code\":200,\"data\":{\"id\":8}}")
        }
        let create = try action("subscriptions", "create", id: nil, fields: ["type": "file", "url": url, "alias": "market", "schedule": "0 2 * * *"])
        try create.validate(item: nil)
        let preview = proposal(create, item: nil)
        let edited = try preview.revising(fields: preview.editingFields.merging(["name": "行情同步"], uniquingKeysWith: { _, new in new }), enabled: true)
        precondition(writes == 0 && edited.editingFields["type"] == "file", "Draft edits must not submit a subscription")
        try await edited.submit(using: panel, ensureSession: {})
        precondition(writes == 1, "Confirming a file subscription sends only the subscription request")

        let existing = #"{"id":8,"type":"file","url":"https://example.test/old.py","alias":"market","schedule_type":"crontab","schedule":"0 2 * * *","autoAddCron":1,"status":1}"#
        let subscriptionItem = try item(existing, resource: .subscriptions)
        let updater = try client { request in
            if request.httpMethod == "GET" { return (200, "{\"code\":200,\"data\":[" + existing + "]}") }
            writes += 1
            let body = try JSONDecoder().decode(QinglongJSON.self, from: AgentPanelProtocol.body(request))
            precondition(request.httpMethod == "PUT" && body["type"].text == "file" && body["autoAddCron"] == .bool(true))
            return (200, "{\"code\":200,\"data\":{\"id\":8}}")
        }
        try await proposal(try action("subscriptions", "update", id: subscriptionItem.id, fields: ["name": "新名称"]), item: subscriptionItem).submit(using: updater, ensureSession: {})
        precondition(writes == 2, "Editing an existing single file must retain file mode")
    }
    static func conversationsAreIsolatedAndRetainCommitMarker() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = QinglongAgentConversationFile(url: directory.appendingPathComponent("one.plist"))
        let other = QinglongAgentConversationFile(url: directory.appendingPathComponent("two.plist"))
        let proposal = QinglongAgentProposal(revision: UUID(), connectionID: "one", action: try action(), item: try item(task), originalContent: nil)
        let messages: [QinglongAgentConversation.Message] = [.init(text: "查询", isUser: true, images: [Data([1,2])]), .init(text: "", isUser: false, html: AssistantHTML("<p>已生成预览</p>"))]
        try file.save(.init(messages: messages, history: Data("[]".utf8), modelKey: "model", format: .openAI, proposal: proposal, commitStarted: true))
        let restored = try file.load()!
        precondition(restored.commitStarted && restored.proposal?.id == proposal.id && restored.proposal?.item == proposal.item)
        precondition(restored.messages.first?.images == [Data([1,2])] && restored.messages.last?.html?.fragment == "<p>已生成预览</p>")
        let isolated = try other.load(); precondition(isolated == nil)
        try file.remove(); try file.remove()
    }

    static func confirmedCardsRetainReplyAndDetails() throws {
        let draft = proposal(try action("crons", "create", id: nil,
            fields: ["name": "连通性检查", "command": "curl --fail https://example.test", "schedule": "*/5 * * * *"]), item: nil)
        let explanation = AssistantHTML("<p>命令会读取进程中的代理环境变量。</p>")!
        var message = QinglongAgentConversation.Message(id: draft.id, text: "", isUser: false, html: explanation,
            operation: .init(proposal: draft, panelName: "测试面板"))
        precondition(message.operation?.begin() == true)
        precondition(message.operation?.finish(.accepted, result: "创建任务的请求已被面板接受。") == true)
        precondition(message.id == draft.id && message.html?.fragment == explanation.fragment)
        precondition(message.operation?.proposal.action.fields == draft.action.fields)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = QinglongAgentConversationFile(url: directory.appendingPathComponent("retained.plist"))
        try file.save(.init(messages: [message], history: Data("[]".utf8), modelKey: "model", format: .openAI,
                            proposal: nil, commitStarted: false))
        let saved = try file.load()!
        precondition(saved.proposal == nil && saved.messages.count == 1)
        let restored = saved.messages[0]
        precondition(restored.id == draft.id && restored.html?.fragment == explanation.fragment)
        precondition(restored.operation?.state == .accepted && restored.operation?.result == message.operation?.result)
        precondition(restored.operation?.proposal.action.fields["command"] == "curl --fail https://example.test")
        precondition(restored.operation?.proposal.action.fields["schedule"] == "*/5 * * * *")
    }

    static func cardTransitionsNeverReplayOperations() throws {
        let draft = proposal(try action(), item: try item(task))
        var pending = QinglongAgentConversation.Operation(proposal: draft, panelName: "测试面板")
        precondition(!pending.finish(.accepted, result: "未点击确认"))
        precondition(pending.begin() && !pending.begin())
        var interrupted = pending
        interrupted.restore()
        precondition(interrupted.state == .unverified && !interrupted.begin())
        precondition(pending.finish(.accepted, result: "已接受") && !pending.begin())
        pending.restore()
        precondition(pending.state == .accepted && pending.result == "已接受")
        var stale = QinglongAgentConversation.Operation(proposal: draft, panelName: "测试面板")
        stale.restore()
        precondition(stale.state == .expired && !stale.begin())
        var discarded = QinglongAgentConversation.Operation(proposal: draft, panelName: "测试面板")
        precondition(discarded.finish(.discarded, result: "未提交") && !discarded.begin())
        for state in [QinglongAgentConversation.Operation.State.failed, .unverified] {
            var failed = QinglongAgentConversation.Operation(proposal: draft, panelName: "测试面板")
            precondition(failed.begin() && failed.finish(state, result: "请先核对远端状态") && !failed.begin())
            precondition(failed.proposal.id == draft.id)
        }
    }

    static func client(_ handler: @escaping (URLRequest) throws -> (Int, String)) throws -> QinglongClient {
        AgentPanelProtocol.respond { request in
            if request.url!.path == "/open/auth/token" { return (200, #"{"code":200,"data":{"token":"test-token","expiration":9999999999}}"#) }
            return try handler(request)
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [AgentPanelProtocol.self]
        var connection = QinglongConnection()
        connection.address = "https://panel.test"; connection.clientID = "test-id"; connection.clientSecret = "test-secret"
        return try .init(connection: connection, session: URLSession(configuration: configuration))
    }
    static func proposal(_ action: QinglongAgentAction, item: QinglongItem?, content: String? = nil) -> QinglongAgentProposal {
        .init(revision: UUID(), connectionID: "panel", action: action, item: item, originalContent: content)
    }
    @MainActor static func submissionRechecksTaskAndRetainsHiddenFields() async throws {
        var writes = 0
        let panel = try client { request in
            if request.httpMethod == "GET" { return (200, "{\"code\":200,\"data\":[" + task + "]}") }
            writes += 1
            let body = try JSONDecoder().decode(QinglongJSON.self, from: AgentPanelProtocol.body(request))
            precondition(body["name"].text == "新名称" && body["task_before"].text == "private hook" && body["labels"].array?.count == 1)
            precondition(request.httpMethod == "PUT" && request.url!.path == "/open/crons")
            return (200, "{\"code\":200,\"data\":" + task + "}")
        }
        let preview = proposal(try action(), item: try item(task))
        precondition(writes == 0)
        try await preview.submit(using: panel, ensureSession: {})
        precondition(writes == 1)
    }
    @MainActor static func expectNoWrite(_ preview: QinglongAgentProposal, response: String, content: String? = nil, check: @escaping () throws -> Void = {}) async throws {
        var writes = 0
        let panel = try client { request in
            if request.httpMethod != "GET" { writes += 1; return (200, #"{"code":200,"data":{}}"#) }
            if request.url!.path.hasSuffix("/detail"), let content { return (200, try QinglongAgentTools.json(["code": 200, "data": content])) }
            return (200, "{\"code\":200,\"data\":[" + response + "]}")
        }
        do { try await preview.submit(using: panel, ensureSession: check); preconditionFailure("Should not submit") }
        catch {}
        precondition(writes == 0)
    }
    @MainActor static func changedResourceNeverWrites() async throws {
        try await expectNoWrite(proposal(try action(), item: try item(task)), response: task.replacingOccurrences(of: "task check.js", with: "task changed.js"))
    }
    @MainActor static func changedFileNeverWrites() async throws {
        let file = try item(#"{"title":"check.js","parent":"","type":"file"}"#, resource: .scripts)
        try await expectNoWrite(proposal(try action("scripts", id: file.id, fields: ["content": "new"]), item: file, content: "original"), response: #"{"title":"check.js","type":"file"}"#, content: "changed by another client")
    }
    @MainActor static func connectionChangeNeverWrites() async throws {
        var checks = 0
        try await expectNoWrite(proposal(try action(), item: try item(task)), response: task, check: {
            checks += 1
            if checks > 1 { throw CancellationError() }
        })
    }
    @MainActor static func runningTaskNeverRunsAgain() async throws {
        let run = try action("crons", "run", fields: [:])
        try await expectNoWrite(proposal(run, item: try item(task)), response: task.replacingOccurrences(of: "\"status\":1", with: "\"status\":0"))
    }
    @MainActor static func uncertainWriteIsNotRetried() async throws {
        var writes = 0
        let panel = try client { request in
            if request.httpMethod == "GET" { return (200, "{\"code\":200,\"data\":[" + task + "]}") }
            writes += 1; throw URLError(.timedOut)
        }
        do { try await proposal(try action(), item: try item(task)).submit(using: panel, ensureSession: {}); preconditionFailure("Expected unknown outcome") }
        catch let failure as QinglongFailure { precondition(failure.outcomeUnknown) }
        precondition(writes == 1)
    }
    @MainActor static func missingCreatedIDDoesNotRepeatCreate() async throws {
        var writes = 0
        let panel = try client { request in
            if request.httpMethod == "GET" { return (200, #"{"code":200,"data":[]}"#) }
            writes += 1; return (200, #"{"code":200,"data":{}}"#)
        }
        let create = try action("crons", "create", id: nil, fields: ["command": "task new.js", "schedule": "0 2 * * *"])
        do { try await proposal(create, item: nil).submit(using: panel, ensureSession: {}); preconditionFailure("Expected incomplete result") }
        catch let failure as QinglongFailure { precondition(failure.outcomeUnknown) }
        precondition(writes == 1)
    }
}
