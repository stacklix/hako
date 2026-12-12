import Foundation

@main struct DeviceServiceTests {
    static func main() throws {
        precondition(DeviceServiceCommand.status == "admin.services.status" && DeviceServiceCommand.start == "admin.services.start"
            && DeviceServiceCommand.stop == "admin.services.stop")
        var device = ConsoleDeviceData()
        device.entries[DeviceServiceCommand.status] = ConsoleCapabilityData(version: 1, result: .string("guardian"))
        device.entries["query.system.metrics"] = ConsoleCapabilityData(version: 1, result: .string("new live sample"))
        device.liveUpdates["query.system.metrics"] = UUID()
        device.mergeQueries(["query.system.metrics": ConsoleCapabilityData(version: 1, result: .string("old query"))], since: [:])
        precondition(device.entries[DeviceServiceCommand.status]?.result?.decode(String.self) == "guardian")
        precondition(device.entries["query.system.metrics"]?.result?.decode(String.self) == "new live sample")
        device.mergeQueries([:], since: device.liveUpdates)
        precondition(device.entries.count == 1 && device.entries[DeviceServiceCommand.status] != nil && device.loaded)
        let checkpoint = device.liveUpdates
        device.mergeQuery(ConsoleCapabilityData(version: 1, result: .string("metrics")), method: "query.system.metrics", since: checkpoint)
        device.mergeQuery(ConsoleCapabilityData(version: 1, error: ConsoleAgentError(code: "query_failed", message: "slow query")),
                          method: "query.codex.usage", since: checkpoint)
        precondition(device.entries["query.system.metrics"]?.result?.decode(String.self) == "metrics")
        precondition(device.entries["query.codex.usage"]?.error?.code == "query_failed")
        precondition(device.entries[DeviceServiceCommand.status]?.result?.decode(String.self) == "guardian")
        device.entries["query.system.metrics"] = ConsoleCapabilityData(version: 1, result: .string("latest live"))
        device.liveUpdates["query.system.metrics"] = UUID()
        device.mergeQuery(ConsoleCapabilityData(version: 1, result: .string("stale read")), method: "query.system.metrics", since: checkpoint)
        precondition(device.entries["query.system.metrics"]?.result?.decode(String.self) == "latest live")
        let decoder = JSONDecoder()
        func snapshot(_ services: String) throws -> DeviceServiceSnapshot {
            try decoder.decode(DeviceServiceSnapshot.self, from: Data("{\"collectedAt\":\"2026-11-15T10:00:00Z\",\"services\":\(services),\"warnings\":[]}".utf8))
        }
        let responding = #"{"name":"image-service","port":8000,"description":"Image service","status":"responding","processes":[{"processId":1,"processName":"python","addresses":["0.0.0.0"]}],"http":{"url":"http://127.0.0.1:8000/","statusCode":404,"elapsedMs":5},"canStart":false,"canStop":true}"#
        let stopped = #"{"name":"workbench","port":8003,"status":"stopped","processes":[],"canStart":true,"canStop":false}"#
        let valid = try snapshot("[\(responding),\(stopped)]")
        precondition(valid.isValid && valid.services[0].status.title == "已响应")
        precondition(valid.services[0].http?.statusCode == 404 && valid.services[0].canStop && valid.services[1].canStart)
        let empty = try snapshot("[]")
        precondition(empty.isValid)
        for invalid in [
            responding.replacingOccurrences(of: "8000", with: "65536"),
            responding.replacingOccurrences(of: "404", with: "503"),
            responding.replacingOccurrences(of: #""elapsedMs":5"#, with: #""elapsedMs":-1"#),
            responding.replacingOccurrences(of: #""canStart":false"#, with: #""canStart":true"#),
            stopped.replacingOccurrences(of: #""canStart":true"#, with: #""canStart":true,"startup":{"state":"starting","message":"正在启动","requestedAt":"now"}"#),
            stopped.replacingOccurrences(of: #""canStop":false"#, with: #""canStop":true"#),
            stopped.replacingOccurrences(of: #""canStart":true"#, with: #""canStart":true,"shutdown":{"state":"stopping","message":"Stopping","requestedAt":"now"}"#),
            responding.replacingOccurrences(of: #""canStop":true"#, with: #""canStop":true,"shutdown":{"state":"stopping","message":"Stopping","requestedAt":"now"}"#)
        ] {
            let value = try snapshot("[\(invalid)]")
            precondition(!value.isValid)
        }
        let duplicate = try snapshot("[\(responding),\(responding)]")
        precondition(!duplicate.isValid)
        let serverError = responding.replacingOccurrences(of: "responding", with: "http_error").replacingOccurrences(of: "404", with: "503")
        let serverErrorSnapshot = try snapshot("[\(serverError)]")
        precondition(serverErrorSnapshot.isValid)
        let failed = responding.replacingOccurrences(of: "responding", with: "unreachable")
            .replacingOccurrences(of: #""statusCode":404"#, with: #""failure":"HTTP 探测超时。""#)
        let failedSnapshot = try snapshot("[\(failed)]")
        precondition(failedSnapshot.isValid)
        let reply = try decoder.decode(DeviceServiceStartReply.self,
            from: Data(#"{"name":"image-service","requestId":"test-id","state":"starting","message":"已提交启动命令"}"#.utf8))
        precondition(reply.state == "starting", "A submitted command must not be presented as a running service")
        let stopReply = try decoder.decode(DeviceServiceStartReply.self,
            from: Data(#"{"name":"image-service","requestId":"test-id","state":"stopping","message":"Stop submitted"}"#.utf8))
        precondition(stopReply.state == "stopping", "A submitted stop must not be presented as a stopped service")
        let stopping = responding.replacingOccurrences(of: #""canStop":true"#, with: #""canStop":false,"shutdown":{"state":"stopping","message":"Stopping","requestedAt":"now"}"#)
        let stoppingSnapshot = try snapshot("[\(stopping)]")
        precondition(stoppingSnapshot.isValid)
        print("Service monitoring HTTP status, validation, duplicate IDs, startup availability and start receipt tests passed")
    }
}
