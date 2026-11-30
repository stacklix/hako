import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

private final class ComposeMock: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var handler: ((URLRequest) throws -> (Int, Data))?
    static func respond(_ value: @escaping (URLRequest) throws -> (Int, Data)) { lock.lock(); defer { lock.unlock() }; handler = value }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            Self.lock.lock(); let handler = Self.handler!; Self.lock.unlock()
            let (code, data) = try handler(request)
            client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: "HTTP/1.1", headerFields: [:])!, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data); client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() { }
}

@main struct ArcaneComposeTests {
    static func main() async throws {
        func json(_ value: Any) throws -> Data { try JSONSerialization.data(withJSONObject: value) }
        let config = URLSessionConfiguration.ephemeral; config.protocolClasses = [ComposeMock.self]
        let session = URLSession(configuration: config); defer { session.invalidateAndCancel() }
        let client = try ArcaneClient(connection: .init(name: "test", address: "https://arcane.example", apiKey: "test"), session: session)
        let agent = try JSONDecoder().decode(ArcaneEnvironment.self, from: json(["id":"nas", "name":"NAS"]))
        let container = try JSONDecoder().decode(ArcaneContainerDetails.self, from: json(["id":"old", "name":"/web", "labels":["com.docker.compose.project":"app", "com.docker.compose.project.working_dir":"/projects/app"]]))
        let project: [String: Any] = ["id":"p1", "name":"app", "path":"/projects/app", "composeContent":"services: {}"]
        ComposeMock.respond { request in
            precondition(request.httpMethod == "GET")
            let value: Any
            if request.url!.path.hasSuffix("/projects") { value = [["id":"p1", "name":"app", "path":"/projects/app"]] }
            else if request.url!.path.hasSuffix("/compose") { value = project }
            else { value = [["id":"old", "names":["/web"], "labels":["com.docker.compose.project":"app"]], ["id":"other", "names":["/unrelated"], "labels":["com.docker.compose.project":"other"]]] }
            return (200, try json(["success":true, "data":value]))
        }
        let target = try await client.composeTarget(agent, container: container)
        precondition(target.project.id == "p1" && target.affectedContainers == ["web"])
        for pull in [false, true] {
            var writes = 0
            ComposeMock.respond { request in
                if request.httpMethod == "GET" { return (200, try json(["success":true, "data":project])) }
                writes += 1
                precondition(request.url!.path == "/api/agents/nas/projects/p1/deploy")
                precondition(URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems == [.init(name: "action", value: "up")])
                let options = try JSONSerialization.jsonObject(with: body(request)) as! [String: Any]
                precondition(options["pullPolicy"] as? String == (pull ? "always" : "never"))
                for flag in ["forceRecreate","build","removeOrphans","recreateVolumes"] { precondition(options[flag] as? Bool == false) }
                return (200, Data("{\"activityId\":\"a1\"}\n{\"log\":\"working\"}\n{\"done\":true}\n".utf8))
            }
            try await client.deployCompose(target, pull: pull)
            precondition(writes == 1)
        }
        for body in ["", "{\"activityId\":\"pending\"}\n", "{\"done\":1}\n", "{\"done\":true}\ntruncated"] {
            do { try ArcaneComposeResponse.confirm(Data(body.utf8)); fatalError("Unconfirmed stream accepted") }
            catch let error as ArcaneFailure { precondition(error.outcomeUnknown == true) }
        }
        do { try ArcaneComposeResponse.confirm(Data("{\"error\":\"private-env-value\"}\n".utf8)); fatalError("Failure accepted") }
        catch let error as ArcaneFailure { precondition(error.outcomeUnknown != true && !error.message.contains("private-env-value")) }
        var writes = 0
        ComposeMock.respond { request in
            if request.httpMethod == "GET" { return (200, try json(["success":true, "data":project])) }
            writes += 1; return (200, Data("{\"activityId\":\"pending\"}\n".utf8))
        }
        do { try await client.deployCompose(target, pull: false); fatalError("Missing completion accepted") }
        catch let error as ArcaneFailure { precondition(error.outcomeUnknown == true) }
        precondition(writes == 1, "Unconfirmed Compose operations must not retry")
        let logs = HakoLogStore.shared.snapshot().entries.map { $0.message + $0.detail }.joined()
        precondition(!logs.contains("private-env-value"))
        print("PASS: Compose target scope, project impact, never/always pull policies, no destructive defaults, completion and no retry")
    }
    static func body(_ request: URLRequest) -> Data {
        if let data = request.httpBody { return data }
        guard let stream = request.httpBodyStream else { return Data() }
        stream.open(); defer { stream.close() }; var result = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while true { let n = stream.read(&buffer, maxLength: buffer.count); if n <= 0 { break }; result.append(buffer, count: n) }
        return result
    }
}
