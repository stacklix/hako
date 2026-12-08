import Foundation

/// Model, HTTP and WebSocket clients follow the host app's session policy.
/// No request body, image, model token or response text is logged here.
enum HTTPTransport {
    static func makeSession(requestTimeout: TimeInterval = 60, resourceTimeout: TimeInterval = 0,
                            delegate: URLSessionDelegate? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = requestTimeout
        if resourceTimeout > 0 { configuration.timeoutIntervalForResource = resourceTimeout }
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
}
