import Foundation

@MainActor private final class RegistrationGate {
    private var opened = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    func wait() async {
        if opened { return }
        await withCheckedContinuation { waiters.append($0) }
    }
    func open() {
        opened = true
        let ready = waiters
        waiters.removeAll()
        ready.forEach { $0.resume() }
    }
}

@main struct HakoPushDeviceRegistrationTests {
    private enum Failure: Error { case unavailable }

    @MainActor static func main() async throws {
        let suite = "HakoPushDeviceRegistrationTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        var now = Date(timeIntervalSince1970: 1_800_000_000)
        var writes = 0
        let registration = HakoPushDeviceRegistration(defaults: defaults, now: { now })
        let current: @MainActor () -> Bool = { true }
        let send: @MainActor () async throws -> Void = { writes += 1 }

        try await registration.register(destination: .hako, key: "account-A-token-A", isCurrent: current, send: send)
        precondition(writes == 1)
        now += 24 * 60 * 60 - 1
        try await registration.register(destination: .hako, key: "account-A-token-A", isCurrent: current, send: send)
        let reopened = HakoPushDeviceRegistration(defaults: defaults, now: { now })
        try await reopened.register(destination: .hako, key: "account-A-token-A", isCurrent: current, send: send)
        precondition(writes == 1, "A recent successful receipt did not survive an app restart")
        now += 1
        try await registration.register(destination: .hako, key: "account-A-token-A", isCurrent: current, send: send)
        precondition(writes == 2, "An expired receipt suppressed registration")
        try await registration.register(destination: .hako, key: "account-A-token-A", force: true, isCurrent: current, send: send)
        precondition(writes == 3, "Explicit notification setup did not confirm registration")
        try await registration.register(destination: .hako, key: "account-A-token-B", isCurrent: current, send: send)
        try await registration.register(destination: .hako, key: "account-B-token-B", isCurrent: current, send: send)
        precondition(writes == 5, "Changed tokens or login contexts reused another receipt")

        do {
            try await registration.register(destination: .hako, key: "failed", isCurrent: current) {
                writes += 1
                throw Failure.unavailable
            }
            preconditionFailure("Registration failure was swallowed")
        } catch Failure.unavailable { }
        try await registration.register(destination: .hako, key: "failed", isCurrent: current, send: send)
        precondition(writes == 7, "A failed registration was cached as successful")
        now -= 1
        try await registration.register(destination: .hako, key: "failed", isCurrent: current, send: send)
        precondition(writes == 8, "Clock rollback extended the receipt lifetime")

        let started = RegistrationGate(), release = RegistrationGate()
        let first = Task { @MainActor in
            try await registration.register(destination: .hako, key: "concurrent", isCurrent: current) {
                writes += 1
                started.open()
                await release.wait()
            }
        }
        await started.wait()
        let duplicateEntered = RegistrationGate(), changedEntered = RegistrationGate()
        let duplicate = Task { @MainActor in
            duplicateEntered.open()
            try await registration.register(destination: .hako, key: "concurrent", isCurrent: current) {
                preconditionFailure("Concurrent callers duplicated the same registration")
            }
        }
        let changed = Task { @MainActor in
            changedEntered.open()
            try await registration.register(destination: .hako, key: "changed-while-pending", isCurrent: current, send: send)
        }
        await duplicateEntered.wait()
        await changedEntered.wait()
        release.open()
        try await first.value
        try await duplicate.value
        try await changed.value
        precondition(writes == 10, "A changed token was dropped during an in-flight registration")

        var active = true
        let staleStarted = RegistrationGate(), staleRelease = RegistrationGate()
        let stale = Task { @MainActor in
            try await registration.register(destination: .hako, key: "stale", isCurrent: { active }) {
                writes += 1
                staleStarted.open()
                await staleRelease.wait()
            }
        }
        await staleStarted.wait()
        active = false
        staleRelease.open()
        do { try await stale.value; preconditionFailure("Stale registration was accepted") }
        catch is CancellationError { }
        try await registration.register(destination: .hako, key: "stale", isCurrent: current, send: send)
        precondition(writes == 12, "A stale response suppressed registration in the current context")

        var buildWrites = 0
        let sendBuild: @MainActor () async throws -> Void = { buildWrites += 1 }
        try await registration.register(destination: .buildService, key: "stale", isCurrent: current, send: sendBuild)
        precondition(buildWrites == 1, "Hako's receipt suppressed Build service's subscription")
        let reopenedShared = HakoPushDeviceRegistration(defaults: defaults, now: { now })
        try await reopenedShared.register(destination: .buildService, key: "stale", isCurrent: current, send: sendBuild)
        try await reopenedShared.register(destination: .hako, key: "stale", isCurrent: current, send: send)
        precondition(buildWrites == 1 && writes == 12, "Shared receipts did not survive restart or overwrote each other")
        try await registration.register(destination: .buildService, key: "changed-build-token", isCurrent: current, send: sendBuild)
        precondition(buildWrites == 2, "A changed Build service token was suppressed")
        now += 24 * 60 * 60
        try await registration.register(destination: .buildService, key: "changed-build-token", isCurrent: current, send: sendBuild)
        precondition(buildWrites == 3, "Build service registration did not refresh after 24 hours")

        let parallelStarted = RegistrationGate(), parallelRelease = RegistrationGate()
        let hako = Task { @MainActor in
            try await registration.register(destination: .hako, key: "parallel", isCurrent: current) {
                writes += 1
                parallelStarted.open()
                await parallelRelease.wait()
            }
        }
        await parallelStarted.wait()
        try await registration.register(destination: .buildService, key: "parallel", isCurrent: current, send: sendBuild)
        precondition(buildWrites == 4, "A slow Hako registration blocked Build service")
        parallelRelease.open()
        try await hako.value
        do {
            try await registration.register(destination: .buildService, key: "partial-failure", isCurrent: current) {
                buildWrites += 1
                throw Failure.unavailable
            }
            preconditionFailure("Build service's failure was swallowed")
        } catch Failure.unavailable { }
        try await registration.register(destination: .hako, key: "parallel", isCurrent: current, send: send)
        precondition(writes == 13, "Build service's failure invalidated Hako's successful receipt")
        try await registration.register(destination: .buildService, key: "partial-failure", isCurrent: current, send: sendBuild)
        precondition(buildWrites == 6, "Build service's failed registration was cached")
        print("PASS: push registration receipt lifetime, restart persistence, changed tokens/accounts, failures, clock rollback, concurrent calls and stale responses")
    }
}
