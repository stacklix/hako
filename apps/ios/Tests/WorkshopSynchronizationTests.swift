import Foundation

@MainActor private final class TestClock {
    private(set) var now = ContinuousClock.now
    private var sleepers: [UUID: (ContinuousClock.Instant, CheckedContinuation<Void, Error>)] = [:]
    var pendingSleeps: Int { sleepers.count }

    func sleep(until deadline: ContinuousClock.Instant) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            try await withCheckedThrowingContinuation { continuation in
                if deadline <= now { continuation.resume() }
                else { sleepers[id] = (deadline, continuation) }
            }
        } onCancel: {
            Task { @MainActor in self.sleepers.removeValue(forKey: id)?.1.resume(throwing: CancellationError()) }
        }
    }

    func advance(by duration: Duration) {
        now = now.advanced(by: duration)
        for (id, sleeper) in sleepers where sleeper.0 <= now {
            sleepers.removeValue(forKey: id)?.1.resume()
        }
    }
}

@MainActor private final class Poller {
    var starts = 0
    var active = 0
    var maxActive = 0
    var ticks = 0

    func run() async {
        starts += 1; active += 1; maxActive = max(maxActive, active)
        defer { active -= 1 }
        while !Task.isCancelled {
            ticks += 1
            do { try await Task.sleep(for: .milliseconds(5)) } catch { return }
        }
    }
}

@main struct WorkshopSynchronizationTests {
    @MainActor static func until(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while !condition() {
            precondition(clock.now < deadline, "Synchronization lifecycle did not reach its expected state")
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    @MainActor static func main() async throws {
        let clock = TestClock()
        let sync = WorkshopSynchronization(grace: .milliseconds(200), now: { clock.now }, sleepUntil: { try await clock.sleep(until: $0) })
        let catalog = Poller()
        let catalogID = UUID(), listOwner = UUID(), detailOwner = UUID()
        let ids = (0..<6).map { _ in UUID() }
        let conversations = (0..<6).map { _ in Poller() }
        sync.register(catalogID, kind: .catalog) { await catalog.run() }
        for (id, poller) in zip(ids, conversations) {
            sync.register(id, kind: .conversation) { await poller.run() }
        }
        sync.enter(listOwner, conversation: false)
        try await until { catalog.active == 1 }
        precondition(conversations.allSatisfy { $0.starts == 0 }, "Cached conversations must not query from the list")
        sync.enter(detailOwner, conversation: true)
        sync.setVisibleConversations([ids[0]])
        try await until { catalog.active == 0 && conversations[0].active == 1 }
        precondition(conversations.dropFirst().allSatisfy { $0.starts == 0 })
        let starts = conversations[0].starts
        sync.restart()
        try await until { conversations[0].starts == starts + 1 && conversations[0].active == 1 }
        precondition(conversations[0].maxActive == 1, "Route replacement must wait for the previous loop")
        sync.setVisibleConversations([ids[1]])
        try await until { conversations[0].active == 0 && conversations[1].active == 1 }
        precondition(conversations.dropFirst(2).allSatisfy { $0.starts == 0 }, "A covering sheet must not wake other cached conversations")
        sync.setForeground(false)
        try await until { conversations.allSatisfy { $0.active == 0 } }
        sync.restart()
        sync.setForeground(true)
        try await until { conversations[1].active == 1 }
        precondition(conversations[0].starts == starts + 1, "Foreground recovery must not revive hidden conversations")
        sync.setVisibleConversations([ids[0]])
        try await until { conversations[0].active == 1 && conversations[1].active == 0 }
        sync.leave(detailOwner)
        sync.setVisibleConversations([])
        try await until { catalog.active == 1 && conversations.allSatisfy { $0.active == 0 } }
        sync.leave(listOwner)
        try await until { clock.pendingSleeps == 1 }
        clock.advance(by: .milliseconds(199))
        await Task.yield()
        precondition(catalog.active == 1, "List refresh keeps its exit grace")
        sync.enter(listOwner, conversation: false)
        try await until { clock.pendingSleeps == 0 }
        clock.advance(by: .milliseconds(201))
        precondition(catalog.active == 1, "Quick reentry cancels expiration")
        sync.leave(listOwner)
        try await until { clock.pendingSleeps == 1 }
        clock.advance(by: .milliseconds(200))
        try await until { catalog.active == 0 }
        sync.leave(listOwner)
        sync.enter(listOwner, conversation: false)
        try await until { catalog.active == 1 }
        let previous = catalog.starts
        sync.removeAll()
        sync.register(catalogID, kind: .catalog) { await catalog.run() }
        try await until { catalog.starts == previous + 1 && catalog.active == 1 }
        precondition(catalog.maxActive == 1 && conversations.allSatisfy { $0.maxActive <= 1 })
        sync.removeAll()
        sync.leave(listOwner)
        print("PASS: only visible conversations sync; cached views stay idle across navigation, sheets, foreground and route recovery; list grace and non-overlapping loops")

    }
}
