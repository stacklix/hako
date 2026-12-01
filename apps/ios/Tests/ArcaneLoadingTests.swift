import Foundation

private final class ArcaneLoadingProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []
    private var pending: [String: [ArcaneLoadingProtocol]] = [:]
    private var holdsContainers = false
    private var containersBody: String?
    private var pendingUpdates: [ArcaneLoadingProtocol] = []

    func setContainersBody(_ body: String?) {
        lock.lock(); defer { lock.unlock() }
        containersBody = body
    }

    func holdContainers(_ value: Bool) {
        lock.lock(); defer { lock.unlock() }
        holdsContainers = value
    }

    func receive(_ request: ArcaneLoadingProtocol) {
        let path = Self.requestKey(request.request)
        lock.lock()
        requests.append(request.request)
        if path.hasSuffix("/images/updates/check") { pendingUpdates.append(request) }
        let automatic = path.hasSuffix("/agents") || path.hasSuffix("/activities") || (path.hasSuffix("/containers") && !holdsContainers)
            || path.hasSuffix("/projects") || path.hasSuffix("/projects/missing-env/compose") || path.hasSuffix("/projects/missing-env/workspace")
            || path.hasSuffix("/projects/missing-env/workspace/file")
        if !automatic { pending[path, default: []].append(request) }
        let listBody = containersBody
        lock.unlock()
        guard automatic else { return }
        if request.request.httpMethod == "PATCH" && path.hasSuffix("/projects/missing-env/workspace") {
            request.complete(#"{"success":true,"data":{"message":"Project workspace updated successfully"}}"#)
        } else if path.hasSuffix("/projects") {
            request.complete(#"{"success":true,"data":[{"id":"missing-env","name":"no-env","path":"/projects/no-env"}]}"#)
        } else if path.hasSuffix("/projects/missing-env/compose") {
            request.complete(#"{"success":true,"data":{"id":"missing-env","name":"no-env","composeContent":"services: {}","composeFileName":"compose.yaml"}}"#)
        } else if path.hasSuffix("/projects/missing-env/workspace") {
            let folder = URLComponents(url: request.request.url!, resolvingAgainstBaseURL: false)!.queryItems?.first { $0.name == "path" }?.value ?? ""
            if folder == "denied" {
                request.complete(#"{"success":false,"error":"permission denied"}"#, status: 403)
            } else if folder.isEmpty {
                request.complete(#"{"success":true,"data":{"files":[],"fileTreeRevision":"","fileTreeTruncated":false}}"#)
            } else {
                let child = folder == "data" ? "nested" : "config.txt"
                request.complete("{\"success\":true,\"data\":{\"files\":[{\"name\":\"\(child)\",\"relativePath\":\"\(folder)/\(child)\",\"size\":0,\"isDirectory\":\(folder == "data"),\"isSymlink\":false,\"editable\":true}],\"fileTreeRevision\":\"\",\"fileTreeTruncated\":false}}")
            }
        } else if path.hasSuffix("/projects/missing-env/workspace/file") {
            request.complete(#"{"success":true,"data":{"relativePath":"config/server.json","content":"{}\n","mimeType":"application/json","size":3,"editable":true}}"#)
        } else if path.hasSuffix("/agents") {
            request.complete(#"{"success":true,"data":[{"id":"0","name":"Local"},{"id":"remote","name":"Remote"}]}"#)
        } else if path.hasSuffix("/activities") {
            request.complete(#"{"success":true,"data":[]}"#)
        } else if path.hasSuffix("/containers") {
            let environment = path.contains("/remote/") ? "remote" : "0"
            request.complete(listBody ?? "{\"success\":true,\"data\":[{\"id\":\"\(environment)-container\",\"state\":\"running\"}]}")
        }
    }

    private static func requestKey(_ request: URLRequest) -> String {
        let parts = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!
        return parts.path + (parts.queryItems?.first { $0.name == "action" }?.value.map { "?action=" + $0 } ?? "")
    }

    func count(_ suffix: String) -> Int {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { Self.requestKey($0).hasSuffix(suffix) }.count
    }

    func writeCount() -> Int {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.httpMethod != "GET" }.count
    }

    func checkedImages() -> [String] {
        lock.lock(); defer { lock.unlock() }
        return requests.filter { $0.url!.path.hasSuffix("/images/updates/check") }.compactMap {
            URLComponents(url: $0.url!, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "imageRef" })?.value
        }
    }

    func completeUpdate(index: Int, body: String, status: Int = 200) {
        lock.lock()
        let request = pendingUpdates[index]
        lock.unlock()
        request.complete(body, status: status)
    }

    func complete(_ suffix: String, index: Int = 0, id: String, status: Int = 200, list: Bool = false, startedAt: String? = nil) {
        lock.lock()
        let matches = pending.first { $0.key.hasSuffix(suffix) }!.value
        let request = matches[index]
        lock.unlock()
        let startField = startedAt.map { ",\"startedAt\":\"\($0)\"" } ?? ""
        let data = list ? "[{\"id\":\"\(id)\",\"state\":\"running\"}]"
            : "{\"id\":\"\(id)\",\"name\":\"/\(id)\",\"state\":{\"status\":\"running\",\"running\":true\(startField)}}"
        request.complete("{\"success\":true,\"data\":\(data)}", status: status)
    }
}

private final class ArcaneLoadingProtocol: URLProtocol, @unchecked Sendable {
    static let probe = ArcaneLoadingProbe()
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { Self.probe.receive(self) }
    override func stopLoading() { }

    func complete(_ body: String, status: Int = 200) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                       headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

@main @MainActor struct ArcaneLoadingTests {
    static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ArcaneLoadingProtocol.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let connection = try ArcaneConnection(name: "Test", address: "https://arcane.example.com", apiKey: "test-key").normalized()
        let client = try ArcaneClient(connection: connection, session: session)
        let suiteName = "hako.arcane-loading-tests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        var createdClients = 0
        let store = ArcaneStore(connection: connection, defaults: defaults) { _ in
            createdClients += 1
            return client
        }
        let firstClient = try store.client()
        let secondClient = try store.client()
        precondition(firstClient === secondClient && createdClients == 1, "Reuse the connection's client/session")

        let probe = ArcaneLoadingProtocol.probe
        let recoverySuite = suiteName + ".compose-recovery"
        let recoveryDefaults = UserDefaults(suiteName: recoverySuite)!
        defer { recoveryDefaults.removePersistentDomain(forName: recoverySuite) }
        let unfinished = ArcaneComposePending(connectionID: connection.id, agentID: "remote", agentName: "NAS", projectID: "p1", projectName: "app", containerID: "old", containerName: "web", pull: false)
        recoveryDefaults.set(try JSONEncoder().encode(unfinished), forKey: "arcane.pending-compose-deployment")
        let recovered = ArcaneStore(connection: connection, defaults: recoveryDefaults) { _ in client }
        precondition(recovered.projectPending?.projectName == "app" && recovered.fileSaveBlockReason != nil && !recovered.canCheckUpdates)
        precondition(probe.writeCount() == 0, "Restoring an unfinished Compose deployment must never replay it")
        do { _ = try recovered.beginTerminalSession(); fatalError("Unconfirmed deployment must block terminal mutations") }
        catch is ArcaneFailure { }
        recovered.acknowledgeUnknownOperation()
        precondition(recovered.projectPending == nil && recoveryDefaults.data(forKey: "arcane.pending-compose-deployment") == nil)
        await store.refresh()
        precondition(probe.count("/agents") == 1 && probe.count("/0/containers") == 1)
        precondition(store.environmentID == "0" && store.containers.first?.id == "0-container" && !store.loading)
        await store.refresh()
        precondition(probe.count("/agents") == 1 && probe.count("/0/containers") == 2,
                     "Polling must request containers directly after initial discovery")
        await store.refresh(forceEnvironments: true)
        precondition(probe.count("/agents") == 2 && probe.count("/0/containers") == 3)
        store.selectEnvironment("remote")
        await store.refresh()
        precondition(probe.count("/agents") == 2 && probe.count("/remote/containers") == 1)
        precondition(store.containers.first?.id == "remote-container" && createdClients == 1)
        let protectedCaddy = try JSONDecoder().decode(ArcaneContainerDetails.self, from: Data(#"{"id":"caddy-protected","name":"/caddy","state":{"status":"running","running":true}}"#.utf8))
        store.start(.stop, container: protectedCaddy, environment: store.environment!)
        precondition(probe.writeCount() == 0 && !store.operationRunning && store.pending == nil,
                     "Stopping caddy must be rejected before persisting an operation or sending any mutation")
        precondition(defaults.data(forKey: "arcane.pending-operation") == nil && store.operationMessage?.contains("停止保护") == true)

        let files = ArcaneFilesData()
        await files.load(client: client, environment: "remote", name: "no-env", workingDir: nil)
        precondition(files.error == nil && files.project?.envContent == nil && files.workspace?.files.isEmpty == true)
        for folder in ["data", "data/nested", "data/nested", "data", ""] {
            await files.load(client: client, environment: "remote", name: "no-env", workingDir: nil, folder: folder)
            precondition(files.error == nil && files.workspace?.folderPath == folder)
            if !folder.isEmpty {
                precondition(files.files.contains { ArcaneWorkspacePath.parent($0.id) == folder }, "Load children from the requested directory, including on refresh")
            }
        }
        await files.load(client: client, environment: "remote", name: "no-env", workingDir: nil, folder: "denied")
        precondition(files.error != nil && files.workspace == nil && files.files.isEmpty,
                     "A failed directory read must not display stale data as an empty or successful directory")
        await files.load(client: client, environment: "remote", name: "no-env", workingDir: nil)
        let envFile = files.files.first { $0.kind == .env }!
        let editorSession = ArcaneFileEditorSession(environment: "remote", project: files.project!, initialFile: envFile)
        let editor = ArcaneFileEditorData()
        precondition(!editor.canSave && editor.saveBlockReason != nil)
        await editor.load(client: client, environment: editorSession.environment, project: editorSession.project, file: editorSession.initialFile)
        precondition(!editor.loading && editor.error == nil && editor.viewable && editor.editable && editor.draft.isEmpty && !editor.dirty,
                     "A missing .env must open as an empty editable document on the first load")
        await editor.save(store: store, environment: editorSession.environment, project: editorSession.project, file: editorSession.initialFile)
        precondition(probe.writeCount() == 0, "Opening a missing .env must never create it or write an empty file")
        await files.load(client: client, environment: "remote", name: "no-env", workingDir: nil)
        precondition(editorSession.initialFile.kind == .env && editor.viewable && editor.error == nil && !editor.loading,
                     "Reloading the directory must not replace the open editor's inputs")
        precondition(!editor.canSave && store.fileSaveBlockReason == nil)
        editor.draft = "ENABLED=true\n"
        precondition(editor.dirty && editor.canSave, "Typing must enable saving without dismissing the keyboard")
        editor.draft = ""
        precondition(!editor.dirty && !editor.canSave, "Undo to the original content must disable saving")
        editor.draft = "ENABLED=true\n"
        precondition(editor.canSave, "Redo or whole-file paste must enable saving again")

        let workspaceFile = ArcaneProjectFile(relativePath: "config/server.json", kind: .workspace)
        let workspaceEditor = ArcaneFileEditorData()
        await workspaceEditor.load(client: client, environment: editorSession.environment, project: editorSession.project, file: workspaceFile)
        precondition(workspaceEditor.editable && !workspaceEditor.dirty && !workspaceEditor.canSave)
        let proposed = "{\"accessLogs\": {\"directory\": \"/app/caddy-logs\"}}\n"
        workspaceEditor.draft = proposed
        precondition(workspaceEditor.dirty && workspaceEditor.canSave)
        let terminal = try store.beginTerminalSession()
        precondition(store.fileSaveBlockReason?.contains("终端") == true)
        let writesBeforeSave = probe.writeCount()
        await workspaceEditor.save(store: store, environment: editorSession.environment, project: editorSession.project, file: workspaceFile)
        precondition(workspaceEditor.error == store.fileSaveBlockReason && workspaceEditor.draft == proposed && workspaceEditor.dirty)
        precondition(probe.writeCount() == writesBeforeSave, "A blocked save must retain the draft without sending a write")
        store.endTerminalSession(terminal)
        precondition(store.fileSaveBlockReason == nil && workspaceEditor.canSave)
        await workspaceEditor.save(store: store, environment: editorSession.environment, project: editorSession.project, file: workspaceFile)
        precondition(probe.writeCount() == writesBeforeSave + 1)
        precondition(workspaceEditor.error == nil && workspaceEditor.notice != nil && workspaceEditor.draft == proposed)
        precondition(!workspaceEditor.dirty && !workspaceEditor.canSave && !workspaceEditor.saving && store.fileSaveBlockReason == nil,
                     "Confirmed workspace save must reset the baseline and release the lock")

        probe.holdContainers(true)
        let cancelledList = Task { await store.refresh() }
        try await waitFor("/remote/containers", count: 2)
        cancelledList.cancel()
        let resumedList = Task { await store.refresh() }
        try await waitFor("/remote/containers", count: 3)
        probe.complete("/remote/containers", index: 1, id: "resumed-list", list: true)
        await resumedList.value
        await cancelledList.value
        precondition(store.containers.first?.id == "resumed-list" && !store.loading && store.error == nil,
                     "Returning to the container list must not skip a load because a cancelled request is still unwinding")
        probe.holdContainers(false)

        let data = ArcaneContainerData()
        let old = Task { await data.refresh(client: client, environment: "0", container: "old") }
        try await waitFor("/containers/old")
        let new = Task { await data.refresh(client: client, environment: "0", container: "new") }
        try await waitFor("/containers/new")
        probe.complete("/containers/old", id: "old")
        let oldResult = await old.value
        precondition(oldResult == nil && data.loading && data.details == nil,
                     "An old completion must not clear the newer loading state")
        probe.complete("/containers/new", id: "new")
        let newResult = await new.value
        precondition(newResult?.id == "new" && data.details?.id == "new" && !data.loading)

        let background = Task { await data.refresh(client: client, environment: "0", container: "new") }
        try await waitFor("/containers/new", count: 2)
        precondition(!data.loading && data.details?.id == "new",
                     "A background detail refresh must preserve visible content and enabled action appearance")
        probe.complete("/containers/new", index: 1, id: "new")
        _ = await background.value
        precondition(!data.loading && data.details?.id == "new")

        let cancelled = Task { await data.refresh(client: client, environment: "0", container: "cancelled") }
        try await waitFor("/containers/cancelled")
        cancelled.cancel()
        let resumed = Task { await data.refresh(client: client, environment: "0", container: "cancelled") }
        try await waitFor("/containers/cancelled", count: 2)
        probe.complete("/containers/cancelled", index: 1, id: "resumed")
        let resumedResult = await resumed.value
        _ = await cancelled.value
        precondition(resumedResult?.id == "resumed" && data.details?.id == "resumed" && data.error == nil && !data.loading,
                     "Returning to a cancelled load must start immediately, without waiting for the next poll")

        let staleFailure = Task { await data.refresh(client: client, environment: "0", container: "stale-failure") }
        try await waitFor("/containers/stale-failure")
        let latest = Task { await data.refresh(client: client, environment: "0", container: "latest") }
        try await waitFor("/containers/latest")
        probe.complete("/containers/latest", id: "latest")
        _ = await latest.value
        probe.complete("/containers/stale-failure", id: "unused", status: 403)
        _ = await staleFailure.value
        precondition(data.details?.id == "latest" && data.error == nil, "Stale errors must not replace newer data")

        let kept = Task { await data.refresh(client: client, environment: "0", container: "kept") }
        try await waitFor("/containers/kept")
        data.reset(keepingDetails: true)
        precondition(data.details?.id == "latest" && !data.loading, "Retargeting after an operation must retain the page until fresh details arrive")
        probe.complete("/containers/kept", id: "obsolete")
        _ = await kept.value
        precondition(data.details?.id == "latest", "A pre-retarget completion cannot overwrite retained details")

        let replaced = Task { await data.refresh(client: client, environment: "0", container: "replaced") }
        try await waitFor("/containers/replaced")
        data.reset()
        probe.complete("/containers/replaced", id: "replaced")
        _ = await replaced.value
        precondition(data.details == nil && !data.loading && data.error == nil, "A replacement must invalidate old requests")

        let target = try JSONDecoder().decode(ArcaneContainerDetails.self, from: Data(#"{"id":"operation-source","name":"/service","state":{"status":"running","running":true}}"#.utf8))
        let environment = store.environment!
        let firstOperation = store.start(.redeploy, container: target, environment: environment)
        precondition(firstOperation != nil && store.operationResult?.id == firstOperation && store.operationResult?.phase == .running)
        precondition(store.activeOperationSource == .management)
        precondition(store.operationStatus(environmentID: "remote", containerID: target.id)?.text == "更新中…")
        precondition(store.operationStatus(environmentID: "0", containerID: target.id) == nil)
        precondition(store.operationStatus(environmentID: "remote", containerID: "other-container") == nil)
        try await waitFor("/operation-source/redeploy")
        probe.holdContainers(true)
        probe.complete("/operation-source/redeploy", id: "operation-replacement")
        try await waitFor("/remote/containers", count: 4)
        precondition(store.pending == nil && store.operationRunning)
        precondition(store.operationResult?.phase == .running, "Loading must stay active until the post-operation list refresh completes")
        precondition(store.operationStatus(environmentID: "remote", containerID: "operation-replacement")?.running == true,
                     "Operation status must follow the replacement ID until the list refresh finishes")
        probe.complete("/remote/containers", index: 2, id: "operation-replacement", list: true)
        try await waitForCompletion(store)
        precondition(store.operationResult?.id == firstOperation && store.operationResult?.phase == .succeeded)
        precondition(store.activeOperationSource == nil, "The corresponding button must stop loading after completion")
        precondition(store.operationStatus(environmentID: "remote", containerID: "operation-replacement") == nil)
        probe.holdContainers(false)

        store.start(.redeploy, container: target, environment: environment)
        precondition(store.operationStatus(environmentID: "remote", containerID: "operation-replacement") == nil,
                     "A prior operation's replacement ID must not be attached to a new operation")
        try await waitFor("/operation-source/redeploy", count: 2)
        probe.complete("/operation-source/redeploy", index: 1, id: "unused", status: 500)
        try await waitForCompletion(store)
        precondition(store.operationStatus(environmentID: "remote", containerID: target.id)?.text == "更新结果待确认",
                     "An uncertain outcome must not keep displaying an active update")
        precondition(store.operationResult?.phase == .failed, "Unknown results end loading and show an error rather than success")
        store.acknowledgeUnknownOperation()
        precondition(store.operationStatus(environmentID: "remote", containerID: target.id) == nil)
        let restartTarget = try JSONDecoder().decode(ArcaneContainerDetails.self, from: Data(#"{"id":"restart-source","name":"/service","state":{"status":"running","running":true,"startedAt":"2026-10-29T16:00:00Z"}}"#.utf8))
        store.start(.restart, container: restartTarget, environment: environment)
        try await waitFor("/containers/restart-source?action=restart")
        probe.complete("/containers/restart-source?action=restart", id: "unused", status: 500)
        try await waitForCompletion(store)
        try await waitFor("/containers/restart-source")
        precondition(store.verifyingOperation && store.pending?.previousStartedAt == "2026-10-29T16:00:00Z")
        let persisted = try JSONDecoder().decode(ArcanePendingOperation.self, from: defaults.data(forKey: "arcane.pending-operation")!)
        precondition(persisted.previousStartedAt == restartTarget.state?.startedAt)
        probe.complete("/containers/restart-source", id: "restart-source", startedAt: "2026-10-29T16:00:00Z")
        try await waitForVerification(store)
        precondition(store.pending != nil, "An unchanged running container must not clear an uncertain restart")
        let writesBeforeVerification = probe.writeCount()
        await store.refresh()
        try await waitFor("/containers/restart-source", count: 2)
        probe.complete("/containers/restart-source", index: 1, id: "restart-source", startedAt: "2026-10-29T17:00:00.123456789Z")
        try await waitForVerification(store)
        precondition(store.pending == nil && defaults.data(forKey: "arcane.pending-operation") == nil)
        precondition(store.operationResult?.phase == .succeeded, "Read-only restart verification can confirm completion without repeating the action")
        precondition(store.operationStatus(environmentID: "remote", containerID: restartTarget.id) == nil)
        precondition(probe.writeCount() == writesBeforeVerification, "Verification must only read status; never repeat the restart")

        probe.setContainersBody(#"{"success":true,"data":[{"id":"a-one","image":"registry.test/a:latest"},{"id":"a-two","image":"registry.test/a:latest"},{"id":"b","image":"registry.test/b:latest"}]}"#)
        store.selectEnvironment("0")
        await store.refresh()
        precondition(store.canCheckUpdates)
        let writesBeforeCheck = probe.writeCount()
        store.checkUpdates()
        store.checkUpdates()
        try await waitFor("/images/updates/check")
        precondition(store.checkingUpdates && !store.canCheckUpdates && store.updateCheckProgress == "0/2")
        precondition(probe.checkedImages() == ["registry.test/a:latest"], "Repeated taps must not start duplicate checks")
        probe.completeUpdate(index: 0, body: #"{"success":true,"data":{"hasUpdate":true,"containerUpdates":{"a-one":{"hasUpdate":false},"a-two":{"hasUpdate":true}}}}"#)
        try await waitFor("/images/updates/check", count: 2)
        precondition(store.updateCheckProgress == "1/2")
        precondition(store.containers.first { $0.id == "a-one" }?.update?.hasUpdate == false)
        precondition(store.containers.first { $0.id == "a-two" }?.update?.hasUpdate == true)
        probe.completeUpdate(index: 1, body: #"{"success":true,"data":{"hasUpdate":false}}"#)
        try await waitForUpdateCheck(store)
        precondition(!store.updateCheckFailed && store.updateCheckMessage?.contains("1 个容器有更新") == true)
        precondition(probe.checkedImages() == ["registry.test/a:latest", "registry.test/b:latest"])
        precondition(probe.writeCount() == writesBeforeCheck, "Image checks must never pull, redeploy or mutate containers")

        store.checkUpdates()
        try await waitFor("/images/updates/check", count: 3)
        store.selectEnvironment("remote")
        await store.refresh()
        store.checkUpdates()
        try await waitFor("/images/updates/check", count: 4)
        try await Task.sleep(for: .milliseconds(30))
        precondition(store.checkingUpdates && store.updateCheckProgress == "0/2" && store.updateCheckMessage == nil,
                     "A cancelled old environment check must not clear a newer check's state")
        precondition(store.containers.allSatisfy { $0.update == nil })
        probe.completeUpdate(index: 3, body: #"{"success":true,"data":{"hasUpdate":false}}"#)
        try await waitFor("/images/updates/check", count: 5)
        probe.completeUpdate(index: 4, body: #"{"success":true,"data":{"hasUpdate":false}}"#)
        try await waitForUpdateCheck(store)

        store.checkUpdates()
        try await waitFor("/images/updates/check", count: 6)
        probe.completeUpdate(index: 5, body: #"{"success":false,"error":"denied"}"#, status: 403)
        try await waitForUpdateCheck(store)
        precondition(store.updateCheckFailed && store.updateCheckMessage?.contains("检查中止") == true)
        precondition(probe.checkedImages().count == 6, "Permission failures must stop remaining image checks")
        precondition(store.containers.allSatisfy { $0.update?.hasUpdate == false }, "Failed requests must retain the last known update state")
        probe.setContainersBody(#"{"success":true,"data":[{"id":"missing-image"}]}"#)
        await store.refresh()
        precondition(!store.canCheckUpdates)
        print("PASS: Arcane session reuse, polling, missing .env first load without writes, editor snapshots, cancellation, stale response isolation and scoped operation lifecycle status")
        print("PASS: batch image checks, deduplication, per-container policies, progress, no container mutations, environment cancellation and permission failures")
    }

    private static func waitFor(_ suffix: String, count: Int = 1) async throws {
        for _ in 0..<500 {
            if ArcaneLoadingProtocol.probe.count(suffix) >= count { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Request did not start: \(suffix)")
    }

    private static func waitForCompletion(_ store: ArcaneStore) async throws {
        for _ in 0..<500 {
            if !store.operationRunning { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Operation did not finish")
    }

    private static func waitForVerification(_ store: ArcaneStore) async throws {
        for _ in 0..<500 {
            if !store.verifyingOperation { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Restart verification did not finish")
    }

    private static func waitForUpdateCheck(_ store: ArcaneStore) async throws {
        for _ in 0..<500 {
            if !store.checkingUpdates { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        fatalError("Image update check did not finish")
    }
}
