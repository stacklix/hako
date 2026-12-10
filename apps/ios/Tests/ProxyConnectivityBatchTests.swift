import Foundation

@MainActor private final class BatchRecorder {
    private(set) var started: [UUID] = []
    private(set) var completed: [UUID] = []
    private(set) var active = 0
    private(set) var maximum = 0
    private var pending: [UUID: CheckedContinuation<Void, Never>] = [:]
    private var startWaiters: [(Int, CheckedContinuation<Void, Never>)] = []
    private var completionWaiters: [(Int, CheckedContinuation<Void, Never>)] = []

    func run(_ address: ProxyConnectivityAddress) async {
        guard !Task.isCancelled else { return }
        started.append(address.id); active += 1; maximum = max(maximum, active)
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending[address.id] = continuation
                signal()
            }
        } onCancel: { Task { @MainActor in self.release(address.id) } }
        active -= 1; completed.append(address.id); signal()
    }
    func release(_ id: UUID) { pending.removeValue(forKey: id)?.resume() }
    func waitForStarts(_ count: Int) async {
        guard started.count < count else { return }
        await withCheckedContinuation { startWaiters.append((count, $0)) }
    }
    func waitForCompletions(_ count: Int) async {
        guard completed.count < count else { return }
        await withCheckedContinuation { completionWaiters.append((count, $0)) }
    }
    private func signal() {
        let starts = startWaiters.filter { $0.0 <= started.count }
        startWaiters.removeAll { $0.0 <= started.count }
        for waiter in starts { waiter.1.resume() }
        let finishes = completionWaiters.filter { $0.0 <= completed.count }
        completionWaiters.removeAll { $0.0 <= completed.count }
        for waiter in finishes { waiter.1.resume() }
    }
}

@main struct ProxyConnectivityBatchTests {
    @MainActor static func main() async {
        let watchdog = Task {
            do { try await Task.sleep(for: .seconds(10)) } catch { return }
            preconditionFailure("Concurrent connectivity batch stalled")
        }
        defer { watchdog.cancel() }
        let addresses = (0..<6).map { ProxyConnectivityAddress(address: "https://check.example/\($0)") }
        let recorder = BatchRecorder()
        let batch = Task { await ProxyConnectivityBatch.run(addresses) { await recorder.run($0) } }
        await recorder.waitForStarts(ProxyConnectivityBatch.concurrencyLimit)
        precondition(recorder.started.count == 4 && recorder.active == 4,
                     "The first four tests must start without waiting for another result")
        recorder.release(addresses[0].id)
        await recorder.waitForStarts(5)
        precondition(recorder.maximum == 4 && recorder.active == 4,
                     "A completed test must release one slot without exceeding the concurrency limit")
        batch.cancel(); await batch.value
        precondition(recorder.started.count == 5 && recorder.active == 0,
                     "Cancellation must stop active tests and never start queued addresses")

        let independent = BatchRecorder()
        let pair = Array(addresses.prefix(2))
        let two = Task { await ProxyConnectivityBatch.run(pair) { await independent.run($0) } }
        await independent.waitForStarts(2)
        independent.release(pair[1].id)
        await independent.waitForCompletions(1)
        precondition(independent.completed == [pair[1].id] && independent.active == 1,
                     "A fast second address must report its result while the first is still pending")
        independent.release(pair[0].id); await two.value

        let cancelled = BatchRecorder()
        let neverStarted = Task { await ProxyConnectivityBatch.run(pair) { await cancelled.run($0) } }
        neverStarted.cancel(); await neverStarted.value
        precondition(cancelled.started.isEmpty)
        print("Concurrent connectivity: independent progress, four-slot bound, queued cancellation and pre-cancelled batches passed")
    }
}
