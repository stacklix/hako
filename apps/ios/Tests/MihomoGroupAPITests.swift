import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class GroupAPI: URLProtocol, @unchecked Sendable {
    static let lock = NSRecursiveLock()
    nonisolated(unsafe) static var mode = "success"
    nonisolated(unsafe) static var writes = 0
    nonisolated(unsafe) static var reads: [String] = []
    nonisolated(unsafe) static var applied = false
    nonisolated(unsafe) static var listeners = false
    static var before: String { listeners ? #"{"listeners":[{"name":"local","type":"socks","listen":"127.0.0.1","port":7891}],"rules":["MATCH,DIRECT"],"authentication":["global:fixture"]}"# : #"{"proxy-groups":[{"name":"Old","type":"select","proxies":["DIRECT"]}]}"# }
    static var after: String { listeners ? #"{"listeners":[{"name":"secure","type":"trojan","listen":"127.0.0.1","port":8443,"allow-insecure":true,"users":[{"username":"phone","password":"fixture"}]}],"rules":["MATCH,DIRECT"],"authentication":["global:fixture"]}"# : #"{"proxy-groups":[{"name":"New","type":"url-test","include-all-proxies":true}]}"# }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func reset(_ value: String, listeners: Bool = false) { lock.lock(); defer { lock.unlock() }; mode = value; Self.listeners = listeners; writes = 0; reads = []; applied = false }
    override func startLoading() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let path = request.url!.path, method = request.httpMethod ?? "GET"
        Self.reads.append(method + " " + path)
        precondition(request.value(forHTTPHeaderField: "Authorization") == (path.hasPrefix("/api/control") ? "Bearer control-fixture" : "Bearer clash-fixture"))
        var status = 200, body: [String: Any] = [:]
        if path.hasSuffix("/editor/preview") {
            body = ["active":true,"profile":["id":"p"],"conflicts":[],"diagnostics":[],"editableYaml":Self.after,"composedYaml":Self.mode == "overridden" ? Self.before : Self.after]
        } else if path.hasSuffix("/editor"), method == "PUT" {
            Self.writes += 1
            if Self.mode == "lost-response" { Self.applied = true; client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
            if Self.mode == "timeout" { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
            if Self.mode == "reject" { status = 409 } else { Self.applied = true; body = ["activeId":"p"] }
        } else if path.hasSuffix("/editor") {
            body = ["active":true,"profile":["id":"p"],"revision":Self.mode == "conflict" ? "new-revision" : "original","conflicts":[],"editableYaml":Self.applied && Self.mode != "saved-mismatch" ? Self.after : Self.before]
        } else if path.hasSuffix("/profiles") {
            let payload = #"[{"id":"p","name":"fixture","type":"remote","active":true}]"#
            respond(status, Data(payload.utf8)); return
        } else if path.hasSuffix("/kernel/status") {
            body = ["status":"running","pid":Self.applied ? 2 : 1]
        } else if path == "/version" { body = ["version":"fixture"] }
        else if path == "/proxies" { body = ["proxies":Self.listeners ? [:] : ["New":["type":Self.mode == "wrong-runtime" ? "Selector" : "URLTest","all":["DIRECT"]]]] }
        else { preconditionFailure("Unexpected request " + path) }
        respond(status, try! JSONSerialization.data(withJSONObject: body))
    }
    private func respond(_ status: Int, _ data: Data) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@main struct MihomoGroupAPITests {
    static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [GroupAPI.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        let operation = MihomoOperation(endpoint: .init(core:"https://core.invalid",control:"https://control.invalid"), secret:"clash-fixture",controlToken:"control-fixture",session:session,route:nil,routeTitle:"fixture",publicAuthentication:true,routeIdentities:[.core:MihomoConnection(routeInstanceID:"home").routeIdentity("core"),.control:MihomoConnection(routeInstanceID:"home").routeIdentity("control")])
        let document = try MihomoGroupEngine.document(GroupAPI.after)
        let draft = MihomoGroupDraft(profileID:"p",profileName:"fixture",revision:"original",source:GroupAPI.before,document:document,changes:["rename"])
        let patch = MihomoJSON.object(["version":.number(1),"baseRevision":.string("original"),"operations":.array([.object(["op":.string("set"),"target":.object(["path":.array([.string("proxy-groups")])]),"value":document.data["proxy-groups"]])])])
        for scenario in ["conflict","overridden","reject","timeout","wrong-runtime","success"] {
            GroupAPI.reset(scenario)
            do {
                try await operation.applyGroups(draft,patch:patch)
                precondition(scenario == "success")
            } catch {
                precondition(scenario != "success")
                if scenario == "timeout" || scenario == "wrong-runtime" { precondition((error as? MihomoFailure)?.outcomeUnknown == true) }
                if scenario == "wrong-runtime" { precondition(error.localizedDescription.contains("运行分组「New」")) }
            }
            precondition(GroupAPI.writes == (["conflict","overridden"].contains(scenario) ? 0 : 1))
        }
        print("Mihomo group API: conflicts and overwritten composition prevent writes; one PUT only; credentials isolated; timeout and runtime mismatch remain unconfirmed; successful apply verified")
        GroupAPI.reset("lost-response")
        let verification = try await operation.prepareGroupApply(draft, patch: patch)
        do { _ = try await operation.submitGroups(draft, patch: patch, verification: verification); preconditionFailure() }
        catch { precondition((error as? MihomoFailure)?.outcomeUnknown == true) }
        precondition(GroupAPI.writes == 1)
        let requestCount = GroupAPI.reads.count
        let confirmed = try await operation.verifyAppliedGroups(draft, patch: patch, verification: verification)
        precondition(confirmed.document == draft.document && GroupAPI.writes == 1)
        precondition(GroupAPI.reads.dropFirst(requestCount).allSatisfy { $0.hasPrefix("GET ") })
        print("Mihomo apply recovery: lost response rechecked with original evidence and GET requests only; no repeated write or restart")
        GroupAPI.reset("success", listeners: true)
        let listenerDocument = try MihomoGroupEngine.document(GroupAPI.after)
        let listenerDraft = MihomoGroupDraft(profileID:"p",profileName:"fixture",revision:"original",source:GroupAPI.before,document:listenerDocument,changes:["listeners"])
        let listenerPatch = MihomoJSON.object(["version":.number(1),"baseRevision":.string("original"),"operations":.array([.object(["op":.string("set"),"target":.object(["path":.array([.string("listeners")])]),"value":listenerDocument.data["listeners"]])])])
        for scenario in ["conflict", "overridden", "reject", "timeout", "saved-mismatch", "success"] {
            GroupAPI.reset(scenario, listeners: true)
            do { try await operation.applyGroups(listenerDraft, patch: listenerPatch); precondition(scenario == "success") }
            catch {
                precondition(scenario != "success")
                if ["timeout", "saved-mismatch"].contains(scenario) { precondition((error as? MihomoFailure)?.outcomeUnknown == true) }
            }
            precondition(GroupAPI.writes == (["conflict", "overridden"].contains(scenario) ? 0 : 1))
        }
        print("Mihomo listener API: revision/composition conflicts, rejection, single write, uncertain timeout and saved configuration verification passed")
    }
}
