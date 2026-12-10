import Foundation

// Runs on the provider's serial queue. A new run or cancellation invalidates
// both late probe replies and already queued attempts from the previous run.
final class ProxyCandidateSequence {
    typealias Reply = (Result<String, Error>) -> Void
    typealias Attempt = (ProxyClient, Int, @escaping Reply) -> Void
    private let schedule: (@escaping () -> Void) -> Void
    private var generation = UUID()
    private var completion: ((Result<(ProxyClient, String), Error>) -> Void)?

    init(schedule: @escaping (@escaping () -> Void) -> Void) { self.schedule = schedule }

    func cancel() { generation = UUID(); completion = nil }

    func start(_ clients: [ProxyClient], attempt: @escaping Attempt,
               completion: @escaping (Result<(ProxyClient, String), Error>) -> Void) {
        cancel(); self.completion = completion
        advance(clients, index: 0, failures: [], token: generation, attempt: attempt)
    }

    private func advance(_ clients: [ProxyClient], index: Int, failures: [String], token: UUID, attempt: @escaping Attempt) {
        guard token == generation, completion != nil else { return }
        guard index < clients.count else {
            finish(.failure(ProxyFailure("未能连接代理：\n" + failures.joined(separator: "\n"))))
            return
        }
        let client = clients[index]
        var replied = false
        attempt(client, index) { [weak self] result in
            guard let self, self.generation == token, self.completion != nil, !replied else { return }
            replied = true
            switch result {
            case .success(let address): self.finish(.success((client, address)))
            case .failure(let error):
                self.schedule { [weak self] in
                    self?.advance(clients, index: index + 1, failures: failures + [client.name + "：" + error.localizedDescription], token: token, attempt: attempt)
                }
            }
        }
    }

    private func finish(_ result: Result<(ProxyClient, String), Error>) {
        let reply = completion; completion = nil; reply?(result)
    }
}
