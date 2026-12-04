import Foundation

@main struct HakoServerCompatibilityTests {
    static func main() {
        func warning(_ server: String = "0.11.0", minimum: String = "0.11.0", client: String = "0.11.0") -> String? {
            let data = Data("{\"serverVersion\":\"\(server)\",\"minimumIosVersion\":\"\(minimum)\",\"minimumAgentVersion\":\"99.0.0\",\"minimumAndroidVersion\":\"99.0.0\"}".utf8)
            return HakoServerCompatibility.evaluate(data, iosVersion: client).warning
        }
        for client in ["0.11.0", "0.11.10", "0.12.0", "1.0.0"] { precondition(warning(client: client) == nil) }
        for server in ["0.1.0", "0.12.0", "1.0.0"] { precondition(warning(server) == nil) }
        precondition(warning(minimum: "0.11.9", client: "0.11.10") == nil)
        for client in ["0.10.99", "0.9.75", "0.11.1"] {
            precondition(warning(minimum: "0.11.2", client: client)?.contains("请升级 Hako iOS") == true)
        }
        for version in ["", "0.11", "0.11.0.", "0.11.0-beta", "0.01.0", "0.11.2147483648", "-1.0.0"] {
            precondition(warning(version) != nil)
            precondition(warning(minimum: version) != nil)
            precondition(warning(client: version) != nil)
        }
        for data in ["{}", "{\"serverVersion\":\"0.11.0\"}", "not-json", "{\"serverVersion\":\"0.11.0\",\"minimumIosVersion\":null}"] {
            precondition(HakoServerCompatibility.evaluate(Data(data.utf8), iosVersion: "0.11.0").warning != nil)
        }
        print("PASS: server-owned iOS floor, equality, higher minor/major, numeric comparison and invalid metadata")
    }
}
