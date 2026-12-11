import Foundation

@main struct ProxyCoreLifecycleTests {
    final class Core { }
    static func main() {
        // Two network changes arrive while the old worker is still exiting.
        // No successor is admitted until exit; only the latest request resumes.
        var exits: [(Result<Void, Error>) -> Void] = []
        let lifecycle = ProxyCoreLifecycle<Core> { _, reply in exits.append(reply) }
        let old = Core(), next = Core()
        precondition(lifecycle.install(old))
        var generation = 1, resumed: [Int] = []
        lifecycle.retire { result in
            if case .success = result, generation == 1 { resumed.append(1) }
        }
        generation = 2
        lifecycle.retire { result in
            if case .success = result, generation == 2 {
                precondition(lifecycle.install(next)); resumed.append(2)
            }
        }
        precondition(exits.count == 1 && lifecycle.current == nil)
        precondition(!lifecycle.install(Core()), "An exiting core is not an empty slot")
        exits.removeFirst()(.success(()))
        precondition(resumed == [2] && lifecycle.current === next)

        // System stop joins an in-flight reconnect and suppresses its resume.
        var stopping = false, stops = 0
        lifecycle.retire { _ in if !stopping { resumed.append(3) } }
        stopping = true
        lifecycle.retire { _ in stops += 1 }
        lifecycle.retire { _ in stops += 1 }
        precondition(exits.count == 1 && stops == 0)
        exits.removeFirst()(.success(()))
        precondition(stops == 2 && resumed == [2])

        // All stop callers share one deadline, each receives one failure, and
        // neither late worker exit nor stale deadline can report success later.
        var deadlines: [DispatchWorkItem] = [], timeouts = 0, failures = 0
        let stop = ProxyCoreStop(schedule: { deadlines.append($0) }, onTimeout: { timeouts += 1 })
        let stalled = ProxyCoreLifecycle<Core> { _, reply in stop.stop(completion: reply) }
        precondition(stalled.install(Core()))
        for _ in 0..<3 { stalled.retire { result in
            guard case .failure = result else { preconditionFailure("Timed-out worker reported clean exit") }
            failures += 1
        } }
        precondition(deadlines.count == 1 && stop.shouldRequestStop)
        deadlines[0].perform()
        precondition(failures == 3 && timeouts == 1 && !stop.shouldRequestStop)
        precondition(!stalled.install(Core()), "Timeout cannot authorize overlapping workers")
        stalled.retire { if case .failure = $0 { failures += 1 } }
        stop.workerExited(); deadlines[0].perform()
        precondition(failures == 4 && timeouts == 1 && !stalled.install(Core()))

        // Direct repeated bridge stop requests also receive callbacks, including
        // a request after exit. A cancelled deadline cannot stop a successor.
        var success = 0, normalDeadlines: [DispatchWorkItem] = []
        let normal = ProxyCoreStop(schedule: { normalDeadlines.append($0) }, onTimeout: { preconditionFailure("Stale timeout") })
        for _ in 0..<3 { normal.stop { if case .success = $0 { success += 1 } } }
        precondition(normalDeadlines.count == 1)
        normal.workerExited()
        normal.stop { if case .success = $0 { success += 1 } }
        normalDeadlines[0].perform()
        precondition(success == 4 && !normal.shouldRequestStop)
        let alreadyExited = ProxyCoreStop(schedule: { _ in preconditionFailure("Exited worker armed a deadline") }, onTimeout: {})
        alreadyExited.workerExited()
        alreadyExited.stop { if case .success = $0 { success += 1 } }
        precondition(success == 5)

        // A different provider object cannot use process-global HEV state while
        // the timed-out worker is alive, nor can a stale owner release its lease.
        let lease = ProxyCoreLease(), first = UUID(), second = UUID()
        precondition(lease.acquire(first) && !lease.acquire(second))
        lease.release(second); precondition(!lease.acquire(second))
        lease.release(first); precondition(lease.acquire(second))
        lease.release(first); precondition(!lease.acquire(first))
        lease.release(second); precondition(lease.acquire(first))
        print("Proxy core lifecycle: serialized replacement, joined stops, bounded failure, stale callbacks and worker lease passed")
    }
}
