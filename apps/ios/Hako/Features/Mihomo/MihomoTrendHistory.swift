import Foundation

enum MihomoTrendRange: Int, CaseIterable, Identifiable {
    case minute = 1, fiveMinutes = 5, fifteenMinutes = 15
    var id: Self { self }
    var title: String { "近\(rawValue)分钟" }
}

struct MihomoTrendSample: Identifiable, Equatable {
    let id: Int
    let time: Date
    let segment: Int
    let rateSegment: Int
    let download: Double?
    let upload: Double?
    let tcp: Int
    let udp: Int
    let unknown: Int
}

// In-memory foreground samples only. Kernel-wide counters include ended connections;
// summing the active connections' individual byte counters would produce false drops.
struct MihomoTrendHistory {
    private(set) var samples: [MihomoTrendSample] = []
    private var previous: (uptime: TimeInterval, download: Double, upload: Double)?
    private var segment = 0
    private var rateSegment = 0
    private var nextID = 0

    mutating func interrupt() {
        previous = nil
        segment += 1
        rateSegment += 1
    }

    static func connections(_ snapshot: MihomoJSON) -> [MihomoJSON]? {
        guard let value = snapshot.object["connections"] else { return nil }
        if value == .null { return [] } // Mihomo emits null for an empty tracker snapshot.
        return value.array
    }

    mutating func append(_ snapshot: MihomoJSON, at time: Date, uptime: TimeInterval) {
        guard let connections = Self.connections(snapshot), uptime.isFinite else { interrupt(); return }
        if let last = samples.last, time <= last.time { interrupt(); return }
        var tcp = 0, udp = 0, unknown = 0
        for value in connections {
            switch value["metadata"]["network"].text.uppercased() {
            case "TCP": tcp += 1
            case "UDP": udp += 1
            default: unknown += 1
            }
        }
        func counter(_ key: String) -> Double? {
            guard let value = snapshot[key].number, value.isFinite, value >= 0 else { return nil }
            return value
        }
        let download = counter("downloadTotal"), upload = counter("uploadTotal")
        var downRate: Double?, upRate: Double?
        if let previous {
            let elapsed = uptime - previous.uptime
            if elapsed <= 0 || elapsed > 6 { interrupt() }
            else if let download, let upload, download >= previous.download, upload >= previous.upload {
                let down = (download - previous.download) / elapsed
                let up = (upload - previous.upload) / elapsed
                if down.isFinite && up.isFinite { downRate = down; upRate = up }
            }
        }
        if downRate == nil { rateSegment += 1 }
        if let download, let upload { previous = (uptime, download, upload) }
        else { previous = nil }
        samples.append(.init(id: nextID, time: time, segment: segment, rateSegment: rateSegment,
                             download: downRate, upload: upRate, tcp: tcp, udp: udp, unknown: unknown))
        nextID += 1
        samples.removeAll { $0.time < time.addingTimeInterval(-900) }
        if samples.count > 901 { samples.removeFirst(samples.count - 901) }
    }

    func visible(_ range: MihomoTrendRange) -> [MihomoTrendSample] {
        guard let last = samples.last else { return [] }
        let start = last.time.addingTimeInterval(-Double(range.rawValue * 60))
        return samples.filter { $0.time >= start }
    }
}
