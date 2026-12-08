import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class ListenerFileAPI: URLProtocol, @unchecked Sendable {
    static let lock = NSRecursiveLock()
    nonisolated(unsafe) static var mode = "success"
    nonisolated(unsafe) static var file: [String: Any]?
    nonisolated(unsafe) static var content = ""
    nonisolated(unsafe) static var creates = 0, updates = 0, activations = 0
    nonisolated(unsafe) static var changedBase = false
    static let base: [String: Any] = ["listeners": [["name":"old", "type":"socks", "listen":"127.0.0.1", "port":7891]], "rules":["MATCH,DIRECT"], "authentication":["fixture-auth"]]
    static func reset(_ scenario: String, existing: Bool = false) {
        lock.lock(); defer { lock.unlock() }
        mode = scenario; file = existing ? ["id":"l","name":"listeners","type":"merge","baseProfileId":"p","enabled":true,"updatedAt":1] : nil
        content = existing ? json(["listeners":base["listeners"]!, "dns":["enable":true]]) : ""
        creates = 0; updates = 0; activations = 0; changedBase = false
    }
    static func json(_ value: Any) -> String { String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self) }
    static func requestBody(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        // URLSession may hand URLProtocol a stream instead of an in-memory body.
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = stream.read(&buffer, maxLength: buffer.count)
            precondition(count >= 0, "Failed to read fixture request body")
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
    }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.lock.lock(); defer { Self.lock.unlock() }
        let path = request.url!.path, method = request.httpMethod ?? "GET"
        precondition(request.value(forHTTPHeaderField:"Authorization") == (path.hasPrefix("/api/control") ? "Bearer control-fixture" : "Bearer core-fixture"))
        let payload = (try? JSONSerialization.jsonObject(with: Self.requestBody(request))) as? [String:Any] ?? [:]
        var status = 200, body: Any = [:]
        if path.hasSuffix("/profiles"), method == "POST" {
            Self.creates += 1
            precondition(payload["name"] as? String == "listeners" && payload["type"] as? String == "merge" && payload["baseProfileId"] as? String == "p")
            precondition(payload["content"] as? String == "{}\n") // Empty creation cannot erase listeners.
            if Self.mode == "timeout-create" { client?.urlProtocol(self,didFailWithError:URLError(.timedOut)); return }
            if Self.mode == "reject-create" { status = 409 }
            else {
                Self.file = ["id":"l","name":"listeners","type":"merge","baseProfileId":Self.mode == "wrong-scope" ? "other" : "p","updatedAt":1]
                Self.content = "{}\n"; body = Self.file!
            }
        } else if path.hasSuffix("/profiles"), method == "GET" {
            body = [["id":"p","name":"fixture","type":"remote","active":true] as [String:Any]] + (Self.file.map { [$0] } ?? [])
        } else if path.hasSuffix("/profiles/l"), method == "PUT" {
            Self.updates += 1
            precondition(payload["enabled"] as? Bool == true && payload["content"] as? String != nil)
            if Self.mode == "timeout-update" { client?.urlProtocol(self,didFailWithError:URLError(.timedOut)); return }
            Self.content = Self.mode == "saved-mismatch" ? "{}" : payload["content"] as! String
            Self.file?["enabled"] = true; Self.file?["updatedAt"] = 2; body = Self.file!
        } else if path.hasSuffix("/profiles/l"), method == "GET" {
            body = ["meta":Self.file!, "content":Self.content]
        } else if path.hasSuffix("/editor") {
            var composed = Self.base
            if let data = Self.content.data(using:.utf8), let stored = try? JSONSerialization.jsonObject(with:data) as? [String:Any], let listeners = stored["listeners"] { composed["listeners"] = listeners }
            if Self.mode == "overridden", Self.updates > 0 { composed["listeners"] = [] }
            body = ["profile":["id":"p"],"active":true,"revision":Self.changedBase ? "changed" : "base","editableYaml":Self.json(Self.base),"composedYaml":Self.json(composed),"composition":Self.file.map { [$0] } ?? [],"conflicts":[],"diagnostics":[]]
        } else if path.hasSuffix("/kernel/status") { body = ["status":"running","pid":Self.activations == 0 || Self.mode == "wrong-kernel" ? 1 : 2] }
        else if path.hasSuffix("/profiles/p/activate") {
            Self.activations += 1
            if Self.mode == "activate-reject" { status = 400 }
            body = ["status":"running","pid":2]
        } else if path == "/version" { body = ["version":"fixture"] }
        else { preconditionFailure("Unexpected listener request " + method + " " + path) }
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:body)); client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() { }
}

@main struct MihomoListenerFileAPITests {
    static func main() async throws {
        let body = Data(#"{"name":"listeners","type":"merge","baseProfileId":"p","content":"{}\n"}"#.utf8)
        for streamed in [false, true] {
            var request = URLRequest(url: URL(string: "https://control.invalid/api/control/profiles")!)
            if streamed { request.httpBodyStream = InputStream(data: body) }
            else { request.httpBody = body }
            precondition(ListenerFileAPI.requestBody(request) == body)
        }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ListenerFileAPI.self]
        let session = URLSession(configuration:config); defer { session.invalidateAndCancel() }
        let operation = MihomoOperation(endpoint:.init(core:"https://core.invalid",control:"https://control.invalid"),secret:"core-fixture",controlToken:"control-fixture",session:session,route:nil,routeTitle:"fixture",publicAuthentication:true,routeIdentities:[.core:MihomoConnection(routeInstanceID:"home").routeIdentity("core"),.control:MihomoConnection(routeInstanceID:"home").routeIdentity("control")])
        for existing in [false,true] {
            for scenario in ["conflict","overridden","timeout-update","saved-mismatch","activate-reject","wrong-kernel","success"] + (existing ? [] : ["timeout-create","reject-create","wrong-scope"]) {
                ListenerFileAPI.reset(scenario,existing:existing)
                let snapshot = try await operation.listenerFileSnapshot()
                var draft = try snapshot.draft
                var root = draft.document.data.object
                root["listeners"] = .array([.object(["name":.string("secure"),"type":.string("trojan"),"listen":.string("127.0.0.1"),"port":.number(8443),"users":.array([.fields(["username":"phone","password":"fixture-password"])]),"allow-insecure":.bool(true)])])
                draft.document.data = .object(root); draft.changes = ["listener"]
                let content = try await operation.previewListenerFile(snapshot,draft:draft)
                if existing {
                    let document = try MihomoGroupEngine.document(content)
                    precondition(document.data["dns"] == .object(["enable":.bool(true)]))
                }
                if scenario == "conflict" { ListenerFileAPI.changedBase = true }
                do {
                    let saved = try await operation.applyListenerFile(snapshot,draft:draft,content:content)
                    precondition(scenario == "success" && saved.file?["name"].text == "listeners" && saved.file?["baseProfileId"].text == "p")
                    precondition(saved.document.listeners == draft.document.listeners)
                } catch {
                    precondition(scenario != "success")
                    if scenario != "conflict" { precondition((error as? MihomoFailure)?.outcomeUnknown == true) }
                }
                precondition(ListenerFileAPI.creates == (existing || scenario == "conflict" ? 0 : 1))
                precondition(ListenerFileAPI.updates == (["conflict","timeout-create","reject-create","wrong-scope"].contains(scenario) ? 0 : 1))
                precondition(ListenerFileAPI.activations == (["success","wrong-kernel","activate-reject"].contains(scenario) ? 1 : 0))
            }
        }
        print("Listener merge file API: scoped creation/reuse, unrelated content, conflicts, one write per stage, composition guards, uncertain failures and kernel verification passed")
    }
}
