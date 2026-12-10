import Foundation
import Combine
import NetworkExtension

@MainActor final class GlobalProxyTestStore: ObservableObject {
    struct TestResult {
        var running = false
        var queued = false
        var status: Int?
        var milliseconds: Int?
        var error: String?
    }
    @Published private(set) var configuration = ProxyConnectivityConfiguration()
    @Published private(set) var results: [UUID: TestResult] = [:]
    @Published private(set) var running = false
    @Published var error: String?
    private var readable = false
    private var generation = UUID()
    private var work: Task<Void, Never>?
    private var selectedClient: ProxyClient?
    private var tunnelSession: NETunnelProviderSession?
    private let queue = DispatchQueue(label: "me.stackli.hako.proxy.manual-check")

    func load() {
        do { configuration = try ProxySharedStore.loadConnectivity(); readable = true; error = nil }
        catch { readable = false; self.error = "无法读取检测地址：" + error.localizedDescription }
    }
    func save(_ address: ProxyConnectivityAddress) throws {
        guard readable, !running else { throw ProxyFailure("请先成功读取检测地址，并等待测试结束。") }
        var next = configuration
        if let index = next.addresses.firstIndex(where: { $0.id == address.id }) { next.addresses[index] = address }
        else { next.addresses.append(address) }
        try persist(next); results[address.id] = nil
    }
    func delete(_ address: ProxyConnectivityAddress) throws {
        guard readable, !running else { throw ProxyFailure("请先成功读取检测地址，并等待测试结束。") }
        var next = configuration; next.addresses.removeAll { $0.id == address.id }
        try persist(next); results[address.id] = nil
    }
    private func persist(_ next: ProxyConnectivityConfiguration) throws {
        let value = try next.validated()
        try ProxySharedStore.saveConnectivity(value); configuration = value; error = nil
    }
    func resetResults() { stop(); results = [:] }
    func stop() {
        generation = UUID(); work?.cancel(); work = nil; running = false
        selectedClient = nil; tunnelSession = nil
        for id in Array(results.keys) where results[id]?.running == true || results[id]?.queued == true {
            results[id] = TestResult(error: "已取消")
        }
    }
    func start(client: ProxyClient, session: NETunnelProviderSession?) {
        guard readable, !running, !configuration.addresses.isEmpty else { return }
        let addresses = configuration.addresses, token = UUID()
        generation = token; results = Dictionary(uniqueKeysWithValues: addresses.map { ($0.id, TestResult(queued: true)) })
        selectedClient = client; tunnelSession = session; error = nil; running = true
        work = Task { [weak self] in
            await ProxyConnectivityBatch.run(addresses) { [weak self] address in
                await self?.test(address, token: token)
            }
            guard let self, self.generation == token else { return }
            self.running = false; self.work = nil; self.selectedClient = nil; self.tunnelSession = nil
        }
    }
    private func test(_ address: ProxyConnectivityAddress, token: UUID) async {
        guard generation == token, !Task.isCancelled, let client = selectedClient else { return }
        results[address.id] = TestResult(running: true)
        let start = Date(), session = tunnelSession
        do {
            let destination = try address.destination()
            let status: Int
            if let session {
                status = try await ProxyTunnelConnectivityTest(session: session, client: client, destination: destination).run()
            } else {
                let probe = ProxyConnectivityProbe(client: client, destination: destination, queue: queue)
                let queue = self.queue
                status = try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { continuation in
                        queue.async { probe.start { continuation.resume(with: $0) } }
                    }
                } onCancel: { queue.async { probe.cancel() } }
            }
            guard generation == token, !Task.isCancelled else { return }
            results[address.id] = TestResult(status: status, milliseconds: max(0, Int(Date().timeIntervalSince(start) * 1000)))
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            results[address.id] = TestResult(error: error.localizedDescription)
        }
    }
}

@MainActor private final class ProxyTunnelConnectivityTest {
    private let session: NETunnelProviderSession
    private let request: ProxyConnectivityRequest
    private var continuation: CheckedContinuation<Int, Error>?
    private var deadline: Task<Void, Never>?

    init(session: NETunnelProviderSession, client: ProxyClient, destination: URL) {
        self.session = session
        request = .init(action: .test, id: UUID(), clientID: client.id, address: destination.absoluteString)
    }
    func run() async throws -> Int {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                self.continuation = continuation
                do {
                    try session.sendProviderMessage(JSONEncoder().encode(request)) { [weak self] data in
                        Task { @MainActor in
                            guard let self, self.continuation != nil else { return }
                            do {
                                guard let data else { throw ProxyFailure("隧道未返回测试结果，请断开重连后重试。") }
                                let reply = try JSONDecoder().decode(ProxyConnectivityReply.self, from: data)
                                if let error = reply.error { throw ProxyFailure(error) }
                                guard let status = reply.status else { throw ProxyFailure("隧道测试结果无效，请断开重连后重试。") }
                                self.finish(.success(status))
                            } catch { self.finish(.failure(error)) }
                        }
                    }
                    deadline = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(35)) } catch { return }
                        self?.cancelRemote()
                        self?.finish(.failure(ProxyFailure("隧道测试未返回结果，请重试。")))
                    }
                } catch { self.finish(.failure(error)) }
            }
        } onCancel: { Task { @MainActor in self.cancelRemote(); self.finish(.failure(CancellationError())) } }
    }
    private func cancelRemote() {
        let cancel = ProxyConnectivityRequest(action: .cancel, id: request.id)
        if let data = try? JSONEncoder().encode(cancel) { try? session.sendProviderMessage(data) { _ in } }
    }
    private func finish(_ result: Result<Int, Error>) {
        guard let continuation else { return }; self.continuation = nil
        deadline?.cancel(); deadline = nil; continuation.resume(with: result)
    }
}
