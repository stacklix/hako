import Foundation
import Network

// This session can only reach the destination through the candidate's own
// authenticated loopback relay. It never falls back to the phone's direct route.
final class ProxyHTTPSConnectivityCheck: NSObject, URLSessionDataDelegate {
    private let queue: DispatchQueue
    private let destination: URL
    private var session: URLSession?
    private var reply: ((Result<Int, Error>) -> Void)?

    init(destination: URL, queue: DispatchQueue) {
        self.destination = destination; self.queue = queue
    }

    func start(via endpoint: ProxyEndpoint, completion: @escaping (Result<Int, Error>) -> Void) {
        reply = completion
        guard let port = UInt16(endpoint.connectionPort).flatMap(NWEndpoint.Port.init(rawValue:)) else {
            finish(.failure(ProxyFailure("本地验证通道端口无效。"))); return
        }
        let configuration = URLSessionConfiguration.ephemeral
        var proxy = Network.ProxyConfiguration(socksv5Proxy: .hostPort(host: .ipv4(.loopback), port: port))
        proxy.allowFailover = false
        proxy.applyCredential(username: endpoint.username, password: endpoint.password)
        configuration.proxyConfigurations = [proxy]
        configuration.protocolClasses = []
        configuration.httpShouldSetCookies = false; configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 12; configuration.timeoutIntervalForResource = 12
        configuration.waitsForConnectivity = false
        let delegates = OperationQueue()
        delegates.maxConcurrentOperationCount = 1; delegates.underlyingQueue = queue
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: delegates)
        self.session = session
        var request = URLRequest(url: destination)
        request.httpMethod = "GET"
        request.setValue("no-cache, no-store", forHTTPHeaderField: "Cache-Control")
        session.dataTask(with: request).resume()
    }

    func cancel() { finish(.failure(ProxyFailure("连接验证已取消。"))) }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // The redirect response itself proves connectivity. Do not let the
        // redirect destination or a loop turn that successful response into failure.
        completionHandler(nil)
        receive(response)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        completionHandler(.cancel) // Headers suffice; never download an unbounded body.
        receive(response)
    }

    private func receive(_ response: URLResponse) {
        guard reply != nil else { return }
        do {
            guard let http = response as? HTTPURLResponse else { throw ProxyFailure("检测地址未返回 HTTPS 响应。") }
            let status = try ProxyConnectivityAddress.validateResponse(status: http.statusCode, url: http.url, destination: destination)
            finish(.success(status))
        } catch { finish(.failure(error)) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard reply != nil else { return }
        finish(.failure(ProxyFailure(ProxyConnectivityAddress.failureMessage)))
    }

    private func finish(_ result: Result<Int, Error>) {
        guard let reply else { return }; self.reply = nil
        session?.invalidateAndCancel(); session = nil
        reply(result)
    }
}
