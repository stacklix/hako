import Foundation

@main struct MihomoTrendTests {
    static func main() {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        func snapshot(_ down: Double?, _ up: Double?, protocols: [String] = ["tcp", "TCP", "UDP", "other", ""]) -> MihomoJSON {
            var fields: [String: MihomoJSON] = ["connections": .array(protocols.map {
                .object(["metadata": .fields(["network": $0]), "download": .number(999_999_999)])
            })]
            if let down { fields["downloadTotal"] = .number(down) }
            if let up { fields["uploadTotal"] = .number(up) }
            return .object(fields)
        }
        var history = MihomoTrendHistory()
        history.append(snapshot(1000, 500), at: start, uptime: 10)
        precondition(history.samples.last?.download == nil)
        precondition(history.samples.last?.tcp == 2 && history.samples.last?.udp == 1 && history.samples.last?.unknown == 2)
        history.append(snapshot(3000, 1000, protocols: []), at: start.addingTimeInterval(2), uptime: 12)
        precondition(history.samples.last?.download == 1000 && history.samples.last?.upload == 250)
        precondition(history.samples.last?.tcp == 0 && history.samples.last?.udp == 0) // Closed connections do not subtract cumulative bytes.
        let continuous = history.samples.last!
        history.interrupt()
        history.append(snapshot(9000, 2000), at: start.addingTimeInterval(4), uptime: 14)
        precondition(history.samples.last?.download == nil && history.samples.last?.segment != continuous.segment)
        history.append(snapshot(10_000, 2200), at: start.addingTimeInterval(6), uptime: 16)
        precondition(history.samples.last?.download == 500)
        history.append(snapshot(100, 50), at: start.addingTimeInterval(8), uptime: 18)
        precondition(history.samples.last?.download == nil) // Reset kernel counters must never produce a negative rate.
        history.append(snapshot(300, 150), at: start.addingTimeInterval(10), uptime: 20)
        precondition(history.samples.last?.download == 100)
        let beforeGap = history.samples.last!
        history.append(snapshot(10_000, 1000), at: start.addingTimeInterval(30), uptime: 40)
        precondition(history.samples.last?.download == nil && history.samples.last?.segment != beforeGap.segment)
        history.append(snapshot(nil, .infinity), at: start.addingTimeInterval(32), uptime: 42)
        precondition(history.samples.last?.download == nil && history.samples.last?.upload == nil)
        history.append(snapshot(12_000, 1100), at: start.addingTimeInterval(34), uptime: 44)
        precondition(history.samples.last?.download == nil)
        let count = history.samples.count
        history.append(.object(["connections": .string("bad")]), at: start.addingTimeInterval(36), uptime: 46)
        precondition(history.samples.count == count)
        precondition(MihomoTrendHistory.connections(.object(["connections": .null])) == [])
        precondition(MihomoTrendHistory.connections(.object([:])) == nil)
        history.append(snapshot(13_000, 1200), at: start.addingTimeInterval(36), uptime: 46)
        precondition(history.samples.last?.download == nil)
        history.append(snapshot(14_000, 1300), at: start.addingTimeInterval(38), uptime: 46)
        precondition(history.samples.last?.download == nil) // Non-increasing monotonic clock.
        var long = MihomoTrendHistory()
        for i in 0...1000 {
            long.append(snapshot(Double(i * 100), Double(i * 10)), at: start.addingTimeInterval(Double(i * 2)), uptime: Double(i * 2))
        }
        precondition(long.samples.count == 451)
        precondition(long.visible(.minute).count == 31 && long.visible(.fiveMinutes).count == 151 && long.visible(.fifteenMinutes).count == 451)
        var rapid = MihomoTrendHistory()
        for i in 0...1200 { rapid.append(snapshot(Double(i), Double(i)), at: start.addingTimeInterval(Double(i) / 10), uptime: Double(i) / 10) }
        precondition(rapid.samples.count == 901)
        print("Mihomo trend tests passed: protocol classification, rates, reset/gaps, invalid snapshots, retention and all time ranges")
    }
}
