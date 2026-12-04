import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class RuleAPI: URLProtocol, @unchecked Sendable {
    static let lock = NSRecursiveLock()
    nonisolated(unsafe) static var mode = "success"
    nonisolated(unsafe) static var writes = 0
    nonisolated(unsafe) static var applied = false
    static let before = #"{"proxy-groups":[{"name":"Proxy","type":"select","proxies":["DIRECT"]}],"rules":["DOMAIN,old.example,DIRECT","MATCH,Proxy"]}"#
    static let after = #"{"proxy-groups":[{"name":"Proxy","type":"select","proxies":["DIRECT"]}],"rules":["DOMAIN-SUFFIX,new.example,Proxy","DOMAIN,old.example,DIRECT","MATCH,Proxy"]}"#
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    static func reset(_ value: String) { lock.lock(); defer { lock.unlock() }; mode = value; writes = 0; applied = false }
    override func startLoading() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let path = request.url!.path, method = request.httpMethod ?? "GET"
        precondition(request.value(forHTTPHeaderField: "Authorization") == (path.hasPrefix("/api/control") ? "Bearer control-fixture" : "Bearer clash-fixture"))
        var status = 200, body: [String: Any] = [:]
        if path.hasSuffix("/editor/preview") {
            body = ["active":true,"profile":["id":"p"],"conflicts":[],"diagnostics":[],"editableYaml":Self.after,"composedYaml":Self.mode == "overridden" ? Self.before : Self.after]
        } else if path.hasSuffix("/editor"), method == "PUT" {
            Self.writes += 1
            if Self.mode == "timeout" { client?.urlProtocol(self, didFailWithError: URLError(.timedOut)); return }
            if Self.mode == "reject" { status = 409 } else { Self.applied = true; body = ["activeId":"p"] }
        } else if path.hasSuffix("/editor") {
            body = ["active":true,"profile":["id":"p"],"revision":Self.mode == "conflict" ? "changed" : "original","conflicts":[],"editableYaml":Self.applied && Self.mode != "saved-mismatch" ? Self.after : Self.before]
        } else if path.hasSuffix("/profiles") {
            respond(status, Data(#"[{"id":"p","name":"fixture","type":"remote","active":true}]"#.utf8)); return
        } else if path.hasSuffix("/kernel/status") { body = ["status":"running","pid":Self.applied ? 2 : 1] }
        else if path == "/version" { body = ["version":"fixture"] }
        else if path == "/proxies" { body = ["proxies":["Proxy":["type":"Selector","all":["DIRECT"]]]] }
        else if path == "/rules" {
            var rules: [[String: Any]] = [["type":"Domain","payload":"old.example","proxy":"DIRECT"],["type":"Match","payload":"","proxy":"Proxy"]]
            if !Self.applied && Self.mode == "bad-baseline" { rules = [] }
            if Self.applied {
                rules.insert(["type":"DomainSuffix","payload":"new.example","proxy":Self.mode == "wrong-policy" ? "DIRECT" : "Proxy"], at: 0)
                if Self.mode == "wrong-order" { rules.swapAt(0,1) }
            }
            body = ["rules":rules]
        } else { preconditionFailure("Unexpected endpoint") }
        respond(status, try! JSONSerialization.data(withJSONObject: body))
    }
    private func respond(_ status: Int, _ data: Data) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@main struct MihomoRuleAPITests {
    static func main() async throws {
        let configuration = URLSessionConfiguration.ephemeral; configuration.protocolClasses = [RuleAPI.self]
        let session = URLSession(configuration: configuration); defer { session.invalidateAndCancel() }
        let operation = MihomoOperation(endpoint: .init(core:"https://core.invalid",control:"https://control.invalid"), secret:"clash-fixture",controlToken:"control-fixture",session:session,route:nil,routeTitle:"fixture",publicAuthentication:true,routeIdentities:[.core:MihomoConnection(routeInstanceID:"home").routeIdentity("core"),.control:MihomoConnection(routeInstanceID:"home").routeIdentity("control")])
        let document = try MihomoGroupEngine.document(RuleAPI.after)
        let draft = MihomoGroupDraft(profileID:"p",profileName:"fixture",revision:"original",source:RuleAPI.before,document:document,changes:["rules"])
        let patch = MihomoJSON.object(["version":.number(1),"baseRevision":.string("original"),"operations":.array([.object(["op":.string("set"),"target":.object(["path":.array([.string("rules")])]),"value":document.data["rules"]])])])
        for scenario in ["conflict","overridden","bad-baseline","reject","timeout","saved-mismatch","wrong-policy","wrong-order","success"] {
            RuleAPI.reset(scenario)
            do { try await operation.applyGroups(draft,patch:patch); precondition(scenario == "success") }
            catch {
                precondition(scenario != "success")
                if ["timeout","saved-mismatch","wrong-policy","wrong-order"].contains(scenario) { precondition((error as? MihomoFailure)?.outcomeUnknown == true) }
            }
            precondition(RuleAPI.writes == (["conflict","overridden","bad-baseline"].contains(scenario) ? 0 : 1))
        }
        print("Mihomo rule API: conflict/composition/baseline guards, credential separation, no write replay, saved-config/policy/order mismatch rejection and verified successful apply passed")
    }
}
