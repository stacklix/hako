import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

@MainActor protocol AuthenticatedServerAccess: AnyObject {
    var requestContext: String { get }
    func openWebSocket(_ path: String, logSource: HakoLogSource) async throws -> (URLSessionWebSocketTask, Data)
}

@MainActor private final class WorkshopTestSocket: WorkshopSocketConnection {
    var workshopUsable = true
    var sent: [[String: Any]] = []
    var queued: [Data] = []
    var receiver: CheckedContinuation<Data, Error>?
    var posts: [[String: Any]] = []
    var responses: [String: Data] = [:]
    var writing = false
    func post(_ data: Data) async throws -> Data {
        let frame = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let id = frame["id"] as! String
        precondition(frame["kind"] == nil)
        posts.append(frame)
        while true {
            try Task.checkCancellation()
            if let response = responses.removeValue(forKey: id) { return response }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    func respond(_ index: Int, id: String? = nil) throws {
        let original = posts[index]["id"] as! String
        responses[original] = try JSONSerialization.data(withJSONObject: ["kind":"result", "id":id ?? original, "result":["answer":index]])
    }
    func sendWorkshop(_ message: URLSessionWebSocketTask.Message) async throws {
        precondition(!writing, "A second encrypted frame started before the previous write completed")
        writing = true
        defer { writing = false }
        let data: Data
        switch message {
        case .string(let text): data = Data(text.utf8)
        case .data: preconditionFailure("Workshop control requests must be text frames")
        @unknown default: preconditionFailure()
        }
        guard let frame = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { preconditionFailure() }
        precondition(["watch", "unwatch"].contains(frame["kind"] as! String))
        sent.append(frame)
        await Task.yield()
    }
    func receiveWorkshopData() async throws -> Data {
        if !queued.isEmpty { return queued.removeFirst() }
        return try await withCheckedThrowingContinuation { receiver = $0 }
    }
    func push(_ frame: [String: Any]) throws {
        let data = try JSONSerialization.data(withJSONObject: frame)
        if let old = receiver { receiver = nil; old.resume(returning: data) } else { queued.append(data) }
    }
    func closeWorkshop() {
        workshopUsable = false
        let old = receiver; receiver = nil
        old?.resume(throwing: CancellationError())
    }
}

@main @MainActor struct WorkshopRequestSocketTests {
    static func main() async throws {
        let spoolDirectory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: spoolDirectory) }
        let spoolFile = spoolDirectory.appendingPathComponent("account-a.json")
        let otherFile = spoolDirectory.appendingPathComponent("account-b.json")
        let spool = WorkshopDiagnosticOutbox()
        try await spool.append("disconnected", detail: "error=NSURLErrorDomain/-1005", file: spoolFile)
        let restartedSpool = WorkshopDiagnosticOutbox()
        let savedBatch = await restartedSpool.batch(file: spoolFile)
        precondition(savedBatch.count == 1)
        let otherBatch = await restartedSpool.batch(file: otherFile)
        precondition(otherBatch.isEmpty, "Reports crossed account boundaries")
        try await restartedSpool.acknowledge(Set(savedBatch.map(\.id)), file: spoolFile)
        let acknowledgedBatch = await restartedSpool.batch(file: spoolFile)
        precondition(acknowledgedBatch.isEmpty)
        let welcome = Data(#"{"kind":"welcome","protocol":"hako.workshop/1"}"#.utf8)
        do { try WorkshopSocketFrame.requireWelcome(Data(#"{"type":"ready"}"#.utf8)); preconditionFailure("Device handshake accepted by Workshop") }
        catch { }
        try await checkHTTP(welcome: welcome)
        try await checkHTTPRecovery()
        let privateError = NSError(domain: NSURLErrorDomain, code: -1005, userInfo: [NSLocalizedDescriptionKey: "secret-token-and-message"])
        precondition(!WorkshopSocketDiagnostics.error(privateError).contains("secret"))
        let multiplex = WorkshopTestSocket()
        var sharedOpens = 0
        let shared = WorkshopRequestSocket(context: { "account" }, open: { sharedOpens += 1; return (multiplex, welcome) }, post: multiplex.post,
            requestTimeout: .milliseconds(30), idleTimeout: .milliseconds(10))
        shared.setPersistent(true)
        var eventsA = 0, eventsB = 0
        let streamA = Task { try await shared.watch(computerID: "PC", operationID: "operation-a", cursor: 7) { _ in eventsA += 1; return true } }
        while multiplex.sent.count < 1 { await Task.yield() }
        let streamB = Task { try await shared.watch(computerID: "PC", operationID: "operation-b", cursor: 9) { _ in eventsB += 1; return true } }
        while multiplex.sent.count < 2 { await Task.yield() }
        let idA = multiplex.sent[0]["id"]!, idB = multiplex.sent[1]["id"]!
        precondition(multiplex.sent[0]["cursor"] as? Int64 == 7 && multiplex.sent[1]["cursor"] as? Int64 == 9)
        try multiplex.push(["kind":"event", "id": idB, "result":["cursor":10]])
        while eventsB == 0 { await Task.yield() }
        precondition(eventsA == 0 && sharedOpens == 1, "Streams must route by subscription ID on one socket")
        let timedOut = Task { try await shared.send("history.read", computerID: "PC") }
        do { _ = try await timedOut.value; preconditionFailure("Expected a single request timeout") } catch { }
        precondition(multiplex.workshopUsable && sharedOpens == 1, "A slow request must not disconnect other conversations")
        streamA.cancel(); _ = try? await streamA.value
        while !multiplex.sent.contains(where: { $0["kind"] as? String == "unwatch" && $0["id"] as? String == idA as? String }) { await Task.yield() }
        try multiplex.push(["kind":"event", "id": idA, "result":["cursor":8]])
        try multiplex.push(["kind":"event", "id": idB, "result":["cursor":11]])
        while eventsB < 2 { await Task.yield() }
        precondition(eventsA == 0 && sharedOpens == 1, "Cancelling one view must preserve the other stream and shared connection")
        streamB.cancel(); _ = try? await streamB.value
        try await Task.sleep(for: .milliseconds(25))
        precondition(multiplex.workshopUsable, "Foreground connection must survive its old idle deadline")
        shared.setPersistent(false)
        precondition(!multiplex.workshopUsable, "Background transition must release the foreground connection")
        let resumed = WorkshopTestSocket()
        var current = resumed
        let reconnecting = WorkshopRequestSocket(context: { "account" }, open: { (current, welcome) }, post: { try await current.post($0) })
        let interrupted = Task { try await reconnecting.watch(computerID: "PC", operationID: "same-operation", cursor: 11) { _ in true } }
        while resumed.receiver == nil || resumed.sent.isEmpty { await Task.yield() }
        let waiting = resumed.receiver; resumed.receiver = nil
        waiting?.resume(throwing: URLError(.networkConnectionLost))
        do { try await interrupted.value; preconditionFailure("Lost connection did not end subscription") } catch { }
        current = WorkshopTestSocket()
        let replacement = current
        let restarted = Task { try await reconnecting.watch(computerID: "PC", operationID: "same-operation", cursor: 12) { _ in false } }
        while replacement.sent.isEmpty { await Task.yield() }
        precondition(replacement.sent[0]["cursor"] as? Int64 == 12, "Reconnection must preserve the caller's updated resume cursor")
        try replacement.push(["kind":"event", "id":replacement.sent[0]["id"]!, "result":["cursor":13]])
        try await restarted.value
        reconnecting.close()
        try await checkEventBatches(welcome: welcome)
        try await checkDownloads()
        print("PASS: independent HTTP requests, push subscriptions, cancellation and reconnect cursors")
    }

    static func until(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition() {
            precondition(ContinuousClock.now < deadline, "Request budget did not reach expected state")
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    static func checkHTTP(welcome: Data) async throws {
        let wire = WorkshopTestSocket()
        var opens = 0, disconnects = 0
        var diagnostics: [String] = []
        let client = WorkshopRequestSocket(context: { "account" }, open: { opens += 1; return (wire, welcome) },
            post: wire.post, computerIDOverride: "paired", diagnostic: { event, _ in diagnostics.append(event) })
        client.onDisconnect = { disconnects += 1 }
        let first = Task { try await client.send("applications.list", computerID: "cached") }
        try await until { wire.posts.count == 1 }
        let second = Task { try await client.send("history.read") }
        try await until { wire.posts.count == 2 }
        precondition(opens == 0 && wire.sent.isEmpty && wire.posts[0]["computerId"] as? String == "paired")
        try wire.respond(1)
        let answer = try await second.value
        let result = try JSONDecoder().decode([String:Int].self, from: answer)
        precondition(result["answer"] == 1)

        let watch = Task { try await client.watch(computerID: "PC", operationID: "op", cursor: 0) { _ in true } }
        try await until { wire.receiver != nil && wire.sent.count == 1 }
        let reader = wire.receiver
        wire.receiver = nil
        reader?.resume(throwing: URLError(.networkConnectionLost))
        do { try await watch.value; preconditionFailure("watch must fail") } catch {}
        precondition(disconnects == 1 && diagnostics.contains("connected") && diagnostics.contains("disconnected"))
        try wire.respond(0)
        _ = try await first.value
        let after = Task { try await client.send("history.read") }
        try await until { wire.posts.count == 3 }
        try wire.respond(2)
        _ = try await after.value
        precondition(opens == 1, "HTTP must work with no push connection")
        let mismatch = Task { try await client.send("commands.start") }
        try await until { wire.posts.count == 4 }
        try wire.respond(3, id: "wrong")
        do { _ = try await mismatch.value; preconditionFailure("accepted substituted reply") } catch {}
        precondition(wire.posts.count == 4, "mutations must never replay")

        let images = (0..<5).map { _ in Task { try await client.send("image.read") } }
        try await until { wire.posts.count == 8 }
        let calls = (0..<4).map { _ in Task { try await client.send("models.list") } }
        try await until { wire.posts.count == 12 }
        precondition(wire.posts.filter { $0["method"] as? String == "image.read" }.count == 4)
        let waiting = Task { try await client.send("never.send") }
        try await Task.sleep(for: .milliseconds(20))
        waiting.cancel()
        _ = try? await waiting.value
        precondition(wire.posts.count == 12)
        for i in 4..<12 { try wire.respond(i) }
        try await until { wire.posts.count == 13 }
        try wire.respond(12)
        for task in images + calls { _ = try await task.value }
        let active = Task { try await client.send("applications.list") }
        try await until { wire.posts.count == 14 }
        client.close()
        do { _ = try await active.value; preconditionFailure("close must cancel in-flight HTTP") } catch {}
        precondition(disconnects == 1)
        var renewals = 0
        let timed = WorkshopRequestSocket(context: { "slow" }, open: { preconditionFailure("unexpected WebSocket") },
            post: wire.post, renewHTTP: { renewals += 1 }, requestTimeout: .milliseconds(40))
        let expired = (0..<8).map { _ in Task { try await timed.send("turn.start") } }
        for task in expired {
            do { _ = try await task.value; preconditionFailure("expected timeout") }
            catch { precondition((error as? URLError)?.code == .timedOut) }
        }
        try await until { wire.posts.count == 22 }
        precondition(renewals == 1, "Concurrent timeouts must retire only the stalled pool")
        let recovered = Task { try await timed.send("history.read") }
        try await until { wire.posts.count == 23 }
        try wire.respond(22)
        _ = try await recovered.value
        timed.close()
        print("PASS: HTTP concurrency, timeout, response binding, no replay and push failure isolation")
    }

    static func checkHTTPRecovery() async throws {
        var renewals = 0
        var ids = Set<String>()
        var route = "original"
        var failure = URLError.Code.networkConnectionLost
        var recover = true
        let client = WorkshopRequestSocket(context: { route }, open: { preconditionFailure() }, post: { data in
            let frame = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            let id = frame["id"] as! String
            precondition(ids.insert(id).inserted)
            precondition((frame["params"] as? [String: Int])?["cursor"] == 7)
            if failure == .cancelled { route = "changed"; throw URLError(.timedOut) }
            if !recover || ids.count == 1 { throw URLError(failure) }
            precondition(renewals == 1)
            return try JSONSerialization.data(withJSONObject: ["kind":"result", "id":id, "result":["ok":true]])
        }, renewHTTP: { renewals += 1 })
        _ = try await client.send("operation.read", params: ["cursor":7])
        precondition(ids.count == 2)
        recover = false
        failure = .timedOut
        do { _ = try await client.send("history.read", params: ["cursor":7]); preconditionFailure() }
        catch let error as URLError { precondition(error.code == .timedOut) }
        precondition(ids.count == 4, "History recovery must stop after a single retry")
        failure = .badServerResponse
        do { _ = try await client.send("operation.read", params: ["cursor":7]); preconditionFailure() }
        catch let error as URLError { precondition(error.code == .badServerResponse) }
        precondition(ids.count == 5 && renewals == 3)
        failure = .cancelled
        do { _ = try await client.send("history.read", params: ["cursor":7]); preconditionFailure() }
        catch is CancellationError {}
        precondition(ids.count == 6 && renewals == 3, "A retry must not cross routes")
    }

    static func checkDownloads() async throws {
        let data = Data((0..<200_003).map { UInt8($0 % 251) })
        let revision = String(repeating: "a", count: 64)
        var active = 0, peak = 0, reads = 0
        func chunk(_ offset: Int, revision: String, content: Data = data) -> WorkshopArtifactChunk {
            let end = min(content.count, offset + WorkshopDownloadTransfer.chunkSize)
            return WorkshopArtifactChunk(id: "file", name: "File", revision: revision, offset: offset, total: content.count,
                content: content.subdata(in: offset..<end).base64EncodedString(), nextOffset: end)
        }
        let downloaded = try await WorkshopDownloadTransfer.read(id: "file", maximum: data.count) { offset, expected in
            reads += 1; active += 1; peak = max(peak, active)
            defer { active -= 1 }
            precondition(offset == 0 ? expected == nil : expected == revision)
            try await Task.sleep(for: .milliseconds(offset % 3 + 1))
            return chunk(offset, revision: revision)
        }
        precondition(downloaded.0 == data && peak == 4 && active == 0 && reads == 9,
            "Downloads must preserve bytes and offsets while keeping four chunks in flight")
        reads = 0
        let cached = try await WorkshopDownloadTransfer.read(id: "file", maximum: data.count, cached: downloaded) { offset, _ in
            reads += 1; return chunk(offset, revision: revision)
        }
        precondition(cached.0 == data && reads == 1, "Reopening a cached revision must only validate its first chunk")
        let empty = try await WorkshopDownloadTransfer.read(id: "file", maximum: 10) { _, _ in chunk(0, revision: revision, content: Data()) }
        precondition(empty.0.isEmpty)
        do {
            _ = try await WorkshopDownloadTransfer.read(id: "file", maximum: data.count) { offset, _ in
                chunk(offset, revision: offset == 0 ? revision : String(repeating: "b", count: 64))
            }
            preconditionFailure("A changed download revision was accepted")
        } catch { }
        let cancelled = Task {
            try await WorkshopDownloadTransfer.read(id: "file", maximum: data.count) { offset, _ in
                if offset > 0 {
                    active += 1; defer { active -= 1 }
                    try await Task.sleep(for: .seconds(10))
                }
                return chunk(offset, revision: revision)
            }
        }
        while active < 4 { await Task.yield() }
        cancelled.cancel()
        do { _ = try await cancelled.value; preconditionFailure("Download cancellation was ignored") } catch { }
        precondition(active == 0, "Download cancellation must drain all in-flight chunks")
        print("PASS: four-chunk downloads, revision validation/cache, empty files and draining cancellation")
    }

    static func checkEventBatches(welcome: Data) async throws {
        let transport = WorkshopTestSocket()
        let client = WorkshopRequestSocket(context: { "account" }, open: { (transport, welcome) }, post: transport.post)
        var batches: [[Int]] = []
        let watcher = Task {
            try await client.watchBatches(computerID: "PC", operationID: "op", cursor: 0, interval: .seconds(60)) { batch in
                batches.append(try batch.map { data in
                    let value = try JSONSerialization.jsonObject(with: data) as! [String: Int]
                    return value["cursor"]!
                })
                return false
            }
        }
        while transport.sent.isEmpty { await Task.yield() }
        let id = transport.sent[0]["id"]!
        for cursor in 1...32 { try transport.push(["kind": "event", "id": id, "result": ["cursor": cursor]]) }
        try await watcher.value
        precondition(batches == [Array(1...32)], "A burst must publish once at the batch limit without reordering or dropping events")

        var quietDeliveries = 0
        let quiet = Task {
            try await client.watchBatches(computerID: "PC", operationID: "quiet", cursor: 0, interval: .milliseconds(5)) { batch in
                quietDeliveries += batch.count; return false
            }
        }
        while !transport.sent.contains(where: { $0["operationId"] as? String == "quiet" }) { await Task.yield() }
        let quietID = transport.sent.first { $0["operationId"] as? String == "quiet" }!["id"]!
        try transport.push(["kind": "event", "id": quietID, "result": ["cursor": 1]])
        try await quiet.value
        precondition(quietDeliveries == 1, "A single event must flush without waiting for another event")

        var cancelledDeliveries = 0
        let cancelled = Task {
            try await client.watchBatches(computerID: "PC", operationID: "cancelled", cursor: 0, interval: .seconds(60)) { _ in
                cancelledDeliveries += 1; return true
            }
        }
        while !transport.sent.contains(where: { $0["operationId"] as? String == "cancelled" }) { await Task.yield() }
        let cancelledID = transport.sent.first { $0["operationId"] as? String == "cancelled" }!["id"]!
        try transport.push(["kind": "event", "id": cancelledID, "result": ["cursor": 1]])
        while !transport.queued.isEmpty || transport.receiver == nil { await Task.yield() }
        cancelled.cancel(); _ = try? await cancelled.value
        precondition(cancelledDeliveries == 0 && transport.workshopUsable, "Cancelling a pending batch must preserve the shared socket and prevent late delivery")

        var release: CheckedContinuation<Void, Never>?
        let overloaded = Task {
            try await client.watchBatches(computerID: "PC", operationID: "overloaded", cursor: 0, interval: .seconds(60)) { _ in
                if release == nil { await withCheckedContinuation { release = $0 } }
                return true
            }
        }
        while !transport.sent.contains(where: { $0["operationId"] as? String == "overloaded" }) { await Task.yield() }
        let overloadedID = transport.sent.first { $0["operationId"] as? String == "overloaded" }!["id"]!
        for cursor in 1...32 { try transport.push(["kind": "event", "id": overloadedID, "result": ["cursor": cursor]]) }
        while release == nil { await Task.yield() }
        for cursor in 33...96 { try transport.push(["kind": "event", "id": overloadedID, "result": ["cursor": cursor]]) }
        while !transport.queued.isEmpty || transport.receiver == nil { await Task.yield() }
        release!.resume()
        do { try await overloaded.value; preconditionFailure("A stalled consumer must recover instead of silently losing events") }
        catch { precondition((error as? URLError)?.code == .dataLengthExceedsMaximum) }
        precondition(transport.workshopUsable, "One overflowing subscription must not interrupt other conversations")
        client.close()

        func payload(_ cursor: Int, _ text: String, state: String = "running", approvals: [[String: Any]] = []) throws -> Data {
            try JSONSerialization.data(withJSONObject: ["operation": ["id": "op", "applicationId": "app", "state": state, "startedAt": 1],
                "events": [["kind": "delta", "id": "reply", "text": text, "role": "assistant", "state": "", "truncated": false]],
                "cursor": cursor, "hasMore": state == "running", "approvals": approvals, "artifacts": [], "followups": []])
        }
        let pages = try await WorkshopSocketDecoder.shared.operationPages([
            payload(1, "你"), payload(2, "好 👋"), payload(2, "DUPLICATE"),
            payload(3, "确认", state: "waiting", approvals: [["id": "approval", "kind": "command", "detail": "run", "questions": []]]),
            payload(4, "完成", state: "completed")], operationID: "op", after: 0)
        precondition(pages.count == 3 && pages.map(\.cursor) == [2, 3, 4])
        precondition(pages[0].events.map(\.text) == ["你", "好 👋"] && pages[0].hasMore)
        precondition(pages[1].approvals.first?.id == "approval" && pages[2].operation.state == "completed" && !pages[2].hasMore,
            "Batching must retain approval and terminal boundaries with their own cursor")
        do {
            _ = try await WorkshopSocketDecoder.shared.operationPages([payload(1, "old")], operationID: "op", after: 2)
            preconditionFailure("A regressing cursor must trigger recovery")
        } catch { }
        do {
            _ = try await WorkshopSocketDecoder.shared.operationPages([payload(1, "wrong operation")], operationID: "other", after: 0)
            preconditionFailure("A mismatched operation must not publish")
        } catch { }
        let largeInteger = try await WorkshopSocketDecoder.shared.frame(Data(#"{"kind":"result","id":"integer","result":{"cursor":9223372036854775807}}"#.utf8))
        let value = try JSONSerialization.jsonObject(with: largeInteger.result.get()) as! [String: NSNumber]
        precondition(value["cursor"]?.int64Value == Int64.max, "Background decoding must preserve exact integer cursors")
        print("PASS: bounded event batches, timed delivery, cancellation, overflow recovery, Unicode, duplicate cursors, approval/terminal boundaries and integer precision")
    }
}
