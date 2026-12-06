import Foundation

/// The model client uses the same system HTTP/proxy policy in the extension.
/// No request body, image, model token or response text is logged here.
enum HTTPTransport {
    static func makeSession(requestTimeout: TimeInterval = 60, resourceTimeout: TimeInterval = 0,
                            delegate: URLSessionDelegate? = nil) -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = requestTimeout
        if resourceTimeout > 0 { configuration.timeoutIntervalForResource = resourceTimeout }
        return URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }
}
