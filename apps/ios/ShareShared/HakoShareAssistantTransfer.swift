#if os(iOS)
import Foundation
import CryptoKit

extension LanguageModelProfile {
    func investmentAssistantKey() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let encoded = try encoder.encode(configuration)
        let value = id.uuidString + String(decoding: encoded, as: UTF8.self)
        return Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

/// Each extension invocation owns a distinct background session. The containing
/// app reconnects only when iOS delivers that session's completion events.
final class HakoShareAssistantTransfer: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate, @unchecked Sendable {
    static let didChange = Notification.Name("HakoShareAssistantTransfer.didChange")
    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var transfers: [String: HakoShareAssistantTransfer] = [:]
    }
    private static let registry = Registry()
    private let identifier: String
    private let inbox: HakoShareInbox
    private var session: URLSession!
    private var bytes = Data()
    private var exceededLimit = false
    private var completion: (() -> Void)?

    private init(identifier: String, inbox: HakoShareInbox, completion: (() -> Void)? = nil) {
        self.identifier = identifier; self.inbox = inbox; self.completion = completion
        super.init()
        let configuration = URLSessionConfiguration.background(withIdentifier: identifier)
        configuration.sharedContainerIdentifier = HakoShareInbox.group
        configuration.isDiscretionary = false
        configuration.sessionSendsLaunchEvents = true
        configuration.timeoutIntervalForRequest = HakoShareAssistantJob.recognitionTimeout
        configuration.timeoutIntervalForResource = HakoShareAssistantJob.recognitionTimeout
        let queue = OperationQueue(); queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    @MainActor
    static func enqueue(item: HakoShareItem, images: [HakoSharedImage], inbox: HakoShareInbox) throws {
        if let job = try inbox.assistantJob(for: item.id), job.state == .recognizing || job.state == .recognized { return }
        guard let settings = try HakoShareKeychain.load(HakoShareSettings.self, account: "settings"),
              !settings.assistantScope.isEmpty else { throw HakoShareError("请先在 Hako 中登录，再分享截图。") }
        guard let profile = try HakoShareKeychain.load(LanguageModelProfile.self, account: "model") else {
            throw HakoShareError("请先在 Hako 设置中配置大模型，再分享截图。")
        }
        let client = LanguageModelClient(configuration: profile.configuration)
        let harness = InvestmentAgentHarness.sharedScreenshot(createdAt: item.createdAt)
        let user = client.userMessage(item.investmentMessage + "\n" + harness.runtime, images: images.map(\.data))
        var request = try client.request(system: harness.system, messages: [user], tools: harness.tools)
        request.timeoutInterval = HakoShareAssistantJob.recognitionTimeout
        guard var body = try JSONSerialization.jsonObject(with: request.httpBody ?? Data()) as? [String: Any] else {
            throw LanguageModelError.unreadable
        }
        body["stream"] = false
        let upload = try inbox.saveAssistantUpload(JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]), for: item.id)
        request.httpBody = nil
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request = HakoHTTPUserAgent.applying(to: request)
        let key = try profile.investmentAssistantKey()
        var job = HakoShareAssistantJob(id: item.id, scope: settings.assistantScope, modelKey: key,
            format: profile.configuration.format.rawValue, state: .prepared, updatedAt: .now)
        try inbox.saveAssistantJob(job)
        let transfer = HakoShareAssistantTransfer(identifier: job.sessionIdentifier, inbox: inbox)
        let task = transfer.session.uploadTask(with: request, fromFile: upload)
        task.taskDescription = item.id.uuidString
        job.state = .recognizing; job.updatedAt = .now
        do { try inbox.saveAssistantJob(job) }
        catch { task.cancel(); transfer.session.invalidateAndCancel(); throw error }
        retain(transfer)
        task.resume()
    }

    static func reconnect(_ identifier: String, completion: @escaping () -> Void) -> Bool {
        guard HakoShareAssistantJob.requestID(identifier) != nil else { return false }
        do {
            let transfer = HakoShareAssistantTransfer(identifier: identifier, inbox: try .shared(), completion: completion)
            retain(transfer)
            return true
        } catch { DispatchQueue.main.async(execute: completion); return true }
    }

    private static func retain(_ transfer: HakoShareAssistantTransfer) {
        registry.lock.lock(); defer { registry.lock.unlock() }
        registry.transfers[transfer.identifier] = transfer
    }

    @MainActor
    static func stop(_ id: UUID, scope: String) async throws {
        let inbox = try HakoShareInbox.shared()
        guard let job = try inbox.assistantJob(for: id) else { throw HakoShareError("后台识别记录不存在。") }
        guard job.scope == scope else { throw CancellationError() }
        guard job.state == .recognizing else { return }
        let retained = registry.lock.withLock { registry.transfers[job.sessionIdentifier] }
        let transfer = retained ?? HakoShareAssistantTransfer(identifier: job.sessionIdentifier, inbox: inbox)
        if retained == nil { retain(transfer) }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            transfer.session.getAllTasks { tasks in
                transfer.session.delegateQueue.addOperation {
                    do {
                        if tasks.isEmpty {
                            // Drain already queued response callbacks before declaring an orphaned job stopped.
                            if var current = try inbox.assistantJob(for: id), current.scope == scope,
                               current.state == .recognizing, try inbox.reply(for: id) == nil {
                                current.issue = current.recognitionExpired() ? "后台识别超时，截图已保留，可重试处理。"
                                    : "后台识别已停止，截图已保留，可重试处理。"
                                current.state = .failed
                                current.updatedAt = .now
                                try inbox.saveAssistantJob(current)
                            }
                            if transfer.completion == nil {
                                transfer.session.finishTasksAndInvalidate()
                                registry.lock.lock(); registry.transfers.removeValue(forKey: transfer.identifier); registry.lock.unlock()
                            }
                            DispatchQueue.main.async { NotificationCenter.default.post(name: didChange, object: nil) }
                        } else {
                            // The completion delegate persists cancellation before the app enables retry.
                            tasks.forEach { $0.cancel() }
                        }
                        continuation.resume()
                    } catch { continuation.resume(throwing: error) }
                }
            }
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard bytes.count + data.count <= 4_000_000 else {
            exceededLimit = true; dataTask.cancel(); return
        }
        bytes.append(data)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        do {
            let size = try location.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? Int.max
            guard size <= 4_000_000 else { exceededLimit = true; return }
            bytes = try Data(contentsOf: location)
        } catch { exceededLimit = true }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        defer {
            if completion == nil {
                session.finishTasksAndInvalidate()
                Self.registry.lock.lock(); Self.registry.transfers.removeValue(forKey: identifier); Self.registry.lock.unlock()
            }
        }
        guard let id = HakoShareAssistantJob.requestID(identifier) else { return }
        do {
            guard var job = try inbox.assistantJob(for: id), job.id == id else { return }
            if try inbox.reply(for: id) != nil { return }
            do {
                if exceededLimit { throw HakoShareError("识别结果过大，请在记账助手中重试。") }
                if let error { throw error }
                guard let status = (task.response as? HTTPURLResponse)?.statusCode else { throw LanguageModelError.unreadable }
                guard (200..<300).contains(status) else { throw LanguageModelError.response(status) }
                guard let format = LanguageModelFormat(rawValue: job.format),
                      let item = try inbox.items().first(where: { $0.id == id }) else { throw LanguageModelError.unreadable }
                let client = LanguageModelClient(configuration: .init(format: format))
                let reply = try client.decode(bytes)
                let harness = InvestmentAgentHarness.sharedScreenshot(createdAt: item.createdAt)
                try harness.validate(reply.calls)
                guard !reply.calls.isEmpty || !reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw LanguageModelError.unreadable
                }
                let images = try inbox.images(for: item)
                let user = client.userMessage(item.investmentMessage, images: images.map(\.data))
                let result = HakoShareAssistantReply(id: id, scope: job.scope, modelKey: job.modelKey, format: job.format,
                    text: reply.text, wireHistory: try JSONSerialization.data(withJSONObject: [[user]]), completedAt: .now,
                    pendingResponse: reply.calls.isEmpty ? nil : bytes)
                try inbox.saveReply(result)
                job.state = .recognized; job.issue = nil
            } catch {
                job.state = .failed
                // NSError descriptions can expose authenticated URLs. Keep network diagnostics numeric.
                if let network = error as? URLError, network.code == .cancelled {
                    job.issue = Date.now.timeIntervalSince(job.updatedAt) >= HakoShareAssistantJob.recognitionTimeout
                        ? "后台识别超时，截图已保留，可重试处理。" : "后台识别已停止，截图已保留，可重试处理。"
                } else if let network = error as? URLError, network.code == .timedOut {
                    job.issue = "后台识别超时，截图已保留，可重试处理。"
                } else {
                    job.issue = (error as? LanguageModelError)?.localizedDescription
                        ?? (error as? HakoShareError)?.message ?? "后台识别未完成，请在记账助手中重试（\((error as NSError).code)）。"
                }
            }
            job.updatedAt = .now
            try inbox.saveAssistantJob(job)
        } catch {
            // The inbox remains intact; foreground refresh reports read/write failures.
        }
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didChange, object: nil) }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let handler = completion; completion = nil
        session.finishTasksAndInvalidate()
        Self.registry.lock.lock(); Self.registry.transfers.removeValue(forKey: identifier); Self.registry.lock.unlock()
        DispatchQueue.main.async { handler?() }
    }
}
#endif
