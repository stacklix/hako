import Foundation

struct HakoError: Error { let message: String }
enum HakoLogSource { case devices }
@MainActor final class FakeAuthentication {
    var authenticated = true, logoutPending = false
    var requestContext = "session-A"
    var agents: [ConsoleAgent] = []
    var fetches = 0
    var changeContextOnFetch = false
    func send(_ path: String, method: String, body: [String: Any]?, logSource: HakoLogSource) async throws -> Data {
        precondition(path == "/api/v1/agents" && method == "GET" && body == nil)
        fetches += 1
        if changeContextOnFetch { requestContext += "-changed" }
        struct List: Encodable { let agents: [ConsoleAgent] }
        return try JSONEncoder().encode(List(agents: agents))
    }
}
@MainActor enum AuthenticatedServerService { static let shared = FakeAuthentication() }
@MainActor final class AgentRequestSocket {
    static var initializations = 0
    static var openings: [(String, String)] = []
    static var responsePath: String?
    init(authentication: FakeAuthentication, logSource: HakoLogSource) { Self.initializations += 1 }
    func send(_ type: String, agentID: String? = nil, body: [String: Any]? = nil) async throws -> Data {
        precondition(type == "module_open" && body?["version"] as? Int == 1)
        let module = body!["module"] as! String, id = agentID!
        Self.openings.append((module, id))
        return try JSONSerialization.data(withJSONObject: ["result": ["module": module, "version": 1,
            "path": Self.responsePath ?? "/ws/workshop/client"]])
    }
}

@main struct HakoAgentsTests {
    @MainActor static func main() async throws {
        let client = AgentRequestSocket.self
        let authentication = AuthenticatedServerService.shared
        let service = ConsoleAgentModules.Service(version: 1, lan: nil)
        authentication.agents = [
            .init(modules: .init(workshop: service), id: "WORK", name: "Workshop", online: true, lastSeen: "", capabilities: []),
            .init(modules: .init(workshop: nil), id: "PROXY", name: "Proxy", online: true, lastSeen: "", capabilities: []),
            .init(modules: .init(workshop: service), id: "OFF", name: "Offline", online: false, lastSeen: "", capabilities: [])
        ]
        let all = try await HakoAgents.list()
        precondition(all.count == 3 && authentication.fetches == 1)
        precondition(all.filter(\.supportsWorkshop).map(\.id) == ["WORK", "OFF"])
        _ = try await HakoAgents.list()
        precondition(authentication.fetches == 1 && client.initializations == 0)
        _ = try await HakoAgents.list(refresh: true)
        precondition(authentication.fetches == 2 && client.initializations == 0)
        authentication.requestContext = "session-B"
        _ = try await HakoAgents.list()
        precondition(authentication.fetches == 3)
        authentication.changeContextOnFetch = true
        do { _ = try await HakoAgents.list(refresh: true); preconditionFailure("Stale catalog returned after account changed") } catch is CancellationError { }
        authentication.changeContextOnFetch = false
        _ = try await HakoAgents.open("workshop", agentID: "WORK")
        precondition(client.openings.count == 1 && client.openings[0].1 == "WORK")
        do { _ = try await HakoAgents.open("proxy", agentID: "WORK"); preconditionFailure("Unsupported module was opened") } catch { }
        do { _ = try await HakoAgents.open("proxy", agentID: "OFF"); preconditionFailure("Offline module was opened") } catch { }
        precondition(client.openings.count == 1)
        client.responsePath = "https://untrusted.invalid/ws"
        do { _ = try await HakoAgents.open("workshop", agentID: "WORK"); preconditionFailure("Untrusted module destination accepted") } catch { }
        AuthenticatedServerService.shared.logoutPending = true
        do { _ = try await HakoAgents.list(); preconditionFailure("Logged-out catalog returned") } catch { }
        print("PASS: HTTP catalog without a control socket, cached and refreshed reads, session isolation, independent child filters/selections, module readiness and destination validation.")
    }
}
