import Foundation
import Combine

/// Host-owned permission and Device Token registration, shared by sub-apps.
@MainActor enum RemoteNotificationRegistration {
    static var prepare: () async throws -> Void = { throw URLError(.unsupportedURL) }
    static var acquireDeviceToken: () async throws -> Data = { throw URLError(.unsupportedURL) }
    private(set) static var deviceToken: Data?
    static let tokenChanges = PassthroughSubject<Data, Never>()
    static func receivedDeviceToken(_ token: Data) {
        deviceToken = token
        tokenChanges.send(token)
    }
}
