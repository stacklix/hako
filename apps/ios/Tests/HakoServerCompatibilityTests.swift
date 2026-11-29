import Foundation

@main struct HakoServerCompatibilityTests {
    static func main() {
        for version in ["0.10.0", "0.10.1", "0.10.10", "0.10.110"] {
            precondition(HakoServerCompatibility.serverWarning(for: version) == nil)
        }
        for version in ["0.9.6", "0.9.110", "0.11.0", "1.0.0", "0..10.0", "0.10.0.", "0.10.0-beta", "0.10.2147483648"] {
            precondition(HakoServerCompatibility.serverWarning(for: version) != nil)
        }
        func warning(_ server: String = "0.10.0", minimum: String = "0.10.0", client: String = "0.10.0") -> String? {
            let data = Data("{\"serverVersion\":\"\(server)\",\"minimumIosVersion\":\"\(minimum)\"}".utf8)
            return HakoServerCompatibility.evaluate(data, iosVersion: client).warning
        }
        precondition(warning() == nil)
        precondition(warning("0.10.110", minimum: "0.10.9", client: "0.10.10") == nil)
        precondition(warning("0.9.6")?.contains("请升级 服务端。") == true)
        precondition(warning(client: "0.9.75")?.contains("请升级 Hako iOS。") == true)
        precondition(warning(minimum: "0.10.2", client: "0.10.1")?.contains("请升级 Hako iOS。") == true)
        precondition(warning(client: "0.11.0")?.contains("请升级 服务端。") == true)
        precondition(warning("0.11.0")?.contains("请升级 Hako iOS。") == true)
        let both = warning("0.9.6", client: "0.9.75")
        precondition(both?.contains("请升级 服务端。") == true && both?.contains("请升级 Hako iOS。") == true)
        for data in ["{}", "{\"serverVersion\":\"0.10.0\"}", "not-json"] {
            precondition(HakoServerCompatibility.evaluate(Data(data.utf8), iosVersion: "0.10.0").warning != nil)
        }
        precondition(warning(client: "0.10.invalid") != nil)
        print("Server compatibility 0.10.x, coordinated proxy retirement, patch floors and invalid metadata passed")
    }
}
