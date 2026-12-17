import Foundation

@main struct DeviceManagementInventoryTests {
    @MainActor static func main() async throws {
        try await testQueryRouting()
        let fixture = Data("ABCD1234".utf8)
        precondition(KagePairingCode.decode("ABCD-1234") == fixture)
        precondition(KagePairingCode.decode(" abcd1234\n") == fixture)
        precondition(KagePairingCode.decode("abcd") == nil)
        precondition(KagePairingCode.decode(String(repeating: "z", count: 32)) == nil)
        precondition(KagePairingCode.decode("ABCD_1234") == nil)
        precondition(KagePairingCode.decode("ABCD-１２３４") == nil)
        precondition(KagePairingCode.format("abcd", previous: "ABC") == "ABCD-")
        precondition(KagePairingCode.format("ABCD-1", previous: "ABCD-") == "ABCD-1")
        precondition(KagePairingCode.format("ABCD", previous: "ABCD-") == "ABC")
        precondition(KagePairingCode.format("ABCD-", previous: "ABCD-1") == "ABCD-")
        precondition(KagePairingCode.format("abcd1234", previous: "") == "ABCD-1234")
        precondition(KagePairingCode.format("ABCD-12345", previous: "ABCD-1234") == "ABCD-1234")
        precondition(KagePairingCode.format("", previous: "ABCD-1234").isEmpty)
        var history = Data()
        let alice = "https://one.example\nalice", bob = "https://one.example\nbob"
        precondition(DeviceAgentHistory.agentID(in: history, scope: alice) == nil)
        history = DeviceAgentHistory.remember("A1234", scope: alice, in: history)
        history = DeviceAgentHistory.remember("B5678", scope: bob, in: history)
        history = DeviceAgentHistory.remember("A9999", scope: alice, in: history)
        precondition(DeviceAgentHistory.agentID(in: history, scope: alice) == "A9999")
        precondition(DeviceAgentHistory.agentID(in: history, scope: bob) == "B5678")
        history = DeviceAgentHistory.remember(nil, scope: alice, in: history)
        precondition(DeviceAgentHistory.agentID(in: history, scope: alice) == nil)
        precondition(DeviceAgentHistory.agentID(in: history, scope: bob) == "B5678")
        precondition(DeviceAgentHistory.agentID(in: history, scope: "https://two.example\nbob") == nil)
        let first = ConsoleAgent(modules: .init(workshop: .init(version: 1, lan: nil)), id: "A1234", name: "工作电脑", online: true,
                                 lastSeen: "2026-11-14T06:00:00Z",
                                 capabilities: [.init(name: "query.system.metrics", version: 1)])
        let second = ConsoleAgent(id: "B5678", name: "备用电脑", online: true, lastSeen: "", capabilities: nil)
        var inventory = DeviceManagementInventory()
        precondition(inventory.selectedAgent(id: nil) == nil)
        let unavailable = inventory.selectedAgent(id: first.id)
        precondition(unavailable?.id == first.id && unavailable?.online == false,
                     "The last opened device must remain reachable when the first list request fails")
        precondition(!inventory.hasFetched && inventory.agents.isEmpty,
                     "An unknown list must not be presented as a confirmed empty list")
        precondition(inventory.connectionState(for: first.id) == .unknown,
                     "A remembered device without a response has unknown connectivity, not confirmed offline")
        let cached = DeviceManagementInventory(cachedAgents: [first, second])
        precondition(cached.agents.allSatisfy { !$0.online } && cached.connectionState(for: first.id) == .unknown,
                     "Cached devices stay non-actionable while loading without an offline badge")

        inventory.receive([first, second])
        precondition(inventory.connectionState(for: first.id) == .online)
        inventory.markOffline(agentID: first.id)
        precondition(inventory.connectionState(for: first.id) == .offline && inventory.connectionState(for: second.id) == .online,
                     "A server-confirmed offline device must not change its peer's state")
        precondition(inventory.selectedAgent(id: first.id)?.online == false)
        precondition(inventory.selectedAgent(id: second.id)?.online == true,
                     "One offline Agent must not mark another Agent offline")
        inventory.markOffline()
        let disconnected = inventory.selectedAgent(id: first.id)!
        precondition(!disconnected.online && disconnected.name == first.name
                     && disconnected.modules?.workshop?.version == 1
                     && disconnected.lastSeen == first.lastSeen
                     && disconnected.capabilities?.first?.name == "query.system.metrics",
                     "Connection failure must retain the device's identity and capabilities")
        precondition(inventory.agents.count == 2 && inventory.agents.allSatisfy { !$0.online })
        inventory.receive([first, second])
        precondition(inventory.selectedAgent(id: first.id)?.online == true,
                     "A successful refresh must recover the online state")
        inventory.markUnknown()
        precondition(inventory.hasFetched && inventory.connectionState(for: first.id) == .unknown && inventory.agents.allSatisfy { !$0.online },
                     "A server connection failure invalidates online status without asserting device offline or forgetting the list")
        inventory.receive([first, second])

        let suite = "DeviceManagementInventoryTests." + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let storage = DeviceManagementInventory.Storage(server: "https://one.example", account: "alice", defaults: defaults)
        storage.save(inventory)
        let reopened = storage.load()
        precondition(reopened.agents.count == 2 && !reopened.hasFetched)
        precondition(reopened.selectedAgent(id: first.id)?.name == first.name)
        precondition(reopened.selectedAgent(id: first.id)?.modules?.workshop?.version == 1,
                     "Offline/cache round trips must preserve the device module metadata")
        precondition(reopened.agents.allSatisfy { !$0.online },
                     "Relaunching offline must not reuse a cached online badge")
        precondition(reopened.connectionState(for: first.id) == .unknown,
                     "Relaunch must not restore a stale offline verdict either")
        var offlineList = cached
        offlineList.receive(cached.agents)
        precondition(offlineList.connectionState(for: first.id) == .offline,
                     "A fetched offline verdict differs from an identical cached boolean")
        let anotherAccount = DeviceManagementInventory.Storage(server: "https://one.example", account: "bob", defaults: defaults)
        let anotherServer = DeviceManagementInventory.Storage(server: "https://two.example", account: "alice", defaults: defaults)
        precondition(anotherAccount.load().agents.isEmpty && anotherServer.load().agents.isEmpty,
                     "Cached devices must be isolated by server and account")

        inventory.receive([])
        precondition(inventory.hasFetched && inventory.selectedAgent(id: first.id) == nil,
                     "A successful empty response is the evidence that a device was removed")
        inventory.markOffline()
        precondition(inventory.selectedAgent(id: first.id) == nil,
                     "A later connection failure must not resurrect a removed device")
        storage.save(inventory)
        precondition(storage.load().agents.isEmpty, "Confirmed removal must replace the cached list")
        defaults.set(Data("invalid".utf8), forKey: storage.key)
        precondition(storage.load().selectedAgent(id: first.id)?.online == false,
                     "An unreadable cache must still preserve the selected device")

        precondition(DeviceManagementFailure.message(for: URLError(.badURL)).contains("连接地址无效"))
        precondition(DeviceManagementFailure.message(for: URLError(.timedOut)).contains("超时"))
        for code: URLError.Code in [.notConnectedToInternet, .cannotConnectToHost, .networkConnectionLost] {
            precondition(DeviceManagementFailure.message(for: URLError(code)).contains("无法连接服务器"))
        }
        print("Device management offline, recovery, removal, cache isolation and error message tests passed")
    }

    @MainActor private static func testQueryRouting() async throws {
        try RouteTokenFixture.install()
        var value = KageProfile(id: "4Ab2X", name: "Desktop", localAddress: "http://desktop.example:12345",
                                grant: Data(repeating: 1, count: 64))
        precondition(value.paired && value.identity.appID == "device-4Ab2X")
        precondition((try? value.selectedEndpoint(trusted: false)) == nil)
        let local = try value.selectedEndpoint(trusted: true).request("/agent/v1/paired")
        precondition(local.url?.host == "desktop.example" && local.url?.port == 12345)
        precondition(local.value(forHTTPHeaderField: "X-App-Token") == nil)
        precondition(local.value(forHTTPHeaderField: "X-App-Id") == nil)
        value.publicEnabled = true
        precondition((try? value.selectedEndpoint(trusted: false)) == nil, "Missing route token")
        try HakoRouteTokens.shared.registerChild(owner: value.owner, applications: [try value.identity.definition()])
        try RouteTokenFixture.rotate(["device-4Ab2X": "test-device-route"])
        let endpoint = try value.selectedEndpoint(trusted: false)
        let socket = try endpoint.request("/agent/v1/terminal/session", socket: true)
        precondition(socket.url?.scheme == "wss" && socket.url?.host == "gateway.example")
        precondition(socket.value(forHTTPHeaderField: "X-App-Id") == "device-4Ab2X")
        precondition(socket.value(forHTTPHeaderField: "X-App-Token") == "test-device-route")
        try RouteTokenFixture.rotate(["device-4Ab2X": "changed-route"])
        let pinned = try endpoint.request("/agent/v1/paired")
        precondition(pinned.value(forHTTPHeaderField: "X-App-Token") == "test-device-route")
        precondition(try! value.selectedEndpoint(trusted: true).local)
        value.localAddress = "http://invalid.example?query"
        precondition((try? value.selectedEndpoint(trusted: true)) == nil, "Invalid internal URL must not switch routes")
        value.localAddress = ""
        precondition(try! value.selectedEndpoint(trusted: true).base.value(forHTTPHeaderField: "X-App-Token") == "changed-route")
        var second = value
        second.id = "ABCDE"
        second.direct = false
        let saved = KageConnections(profiles: [value, second], selectedID: value.id)
        let decoded = try JSONDecoder().decode(KageConnections.self, from: JSONEncoder().encode(saved))
        precondition(decoded.selectedID == value.id && decoded.profiles == [value, second])
    }
}
