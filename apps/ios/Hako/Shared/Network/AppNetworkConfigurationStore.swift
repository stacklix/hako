import Foundation

enum AppNetworkConfigurationStore {
    static let storageKey = "hako.network.configuration"
    static func load(defaults: UserDefaults) -> LocalNetworkConfiguration {
        if let data = defaults.data(forKey: storageKey),
           let saved = try? JSONDecoder().decode(LocalNetworkConfiguration.self, from: data) { return saved }
        return LocalNetworkConfiguration()
    }

}
