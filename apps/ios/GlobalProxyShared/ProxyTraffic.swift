import Foundation

struct ProxyByteCount: Codable, Equatable {
    var upload: Int64 = 0
    var download: Int64 = 0
    var total: Int64 { upload + download }
    static func + (lhs: Self, rhs: Self) -> Self { Self(upload: lhs.upload + rhs.upload, download: lhs.download + rhs.download) }
}

struct ProxyTrafficTotal: Codable, Equatable {
    var local = ProxyByteCount()
    var publicServer = ProxyByteCount()
    var seconds: TimeInterval = 0
    var bytes: ProxyByteCount { local + publicServer }
    mutating func add(_ count: ProxyByteCount, seconds: TimeInterval, scope: ProxyScope) {
        if scope == .local { local = local + count } else { publicServer = publicServer + count }
        self.seconds += seconds
    }
    static func + (lhs: Self, rhs: Self) -> Self {
        Self(local: lhs.local + rhs.local, publicServer: lhs.publicServer + rhs.publicServer, seconds: lhs.seconds + rhs.seconds)
    }
}

struct ProxyTrafficSample: Codable, Identifiable {
    var date: Date
    var upload: Double
    var download: Double
    var id: Date { date }
}

enum ProxyTrafficPeriod: String, CaseIterable, Identifiable {
    case session = "本次", today = "今日", month = "本月"
    var id: Self { self }
}

struct ProxyTrafficBucket: Codable {
    var start: Date
    var total = ProxyTrafficTotal()
}

struct ProxyTrafficLedger: Codable {
    var sessionID = UUID()
    var session = ProxyTrafficTotal()
    var buckets: [ProxyTrafficBucket] = []
    var samples: [ProxyTrafficSample] = []
    var updated = Date()
    var connected = false
    var scope: ProxyScope?
    var clientID: UUID?
    var attempt: Int?
    var attemptCount: Int?
    var activityState: ProxyActivityState?
    var address = ""
    var error: String?

    mutating func beginSession(at date: Date = Date()) {
        sessionID = UUID(); session = ProxyTrafficTotal(); samples = []; updated = date
        connected = false; scope = nil; clientID = nil; attempt = nil; attemptCount = nil; activityState = nil; address = ""; error = nil
    }

    // Split elapsed time and bytes at hour/day boundaries. Reconnecting does not reset the session.
    mutating func record(_ count: ProxyByteCount, from start: Date, to end: Date, scope: ProxyScope, calendar: Calendar = .current) {
        let elapsed = max(0, end.timeIntervalSince(start))
        guard elapsed > 0 else { return }
        session.add(count, seconds: elapsed, scope: scope)
        var cursor = start, used = ProxyByteCount()
        while cursor < end {
            guard let hour = calendar.dateInterval(of: .hour, for: cursor) else { break }
            let next = min(end, hour.end)
            let fraction = next.timeIntervalSince(cursor) / elapsed
            let part = next == end ? ProxyByteCount(upload: count.upload - used.upload, download: count.download - used.download)
                : ProxyByteCount(upload: Int64(Double(count.upload) * fraction), download: Int64(Double(count.download) * fraction))
            if let index = buckets.firstIndex(where: { $0.start == hour.start }) { buckets[index].total.add(part, seconds: next.timeIntervalSince(cursor), scope: scope) }
            else { var bucket = ProxyTrafficBucket(start: hour.start); bucket.total.add(part, seconds: next.timeIntervalSince(cursor), scope: scope); buckets.append(bucket) }
            used = used + part; cursor = next
        }
        samples.append(ProxyTrafficSample(date: end, upload: Double(count.upload) / elapsed, download: Double(count.download) / elapsed))
        samples = Array(samples.suffix(60))
        let cutoff = calendar.date(byAdding: .day, value: -62, to: end) ?? end
        buckets.removeAll { $0.start < cutoff }
        updated = end
    }

    func total(_ period: ProxyTrafficPeriod, at now: Date = Date(), calendar: Calendar = .current) -> ProxyTrafficTotal {
        if period == .session { return session }
        guard let interval = calendar.dateInterval(of: period == .today ? .day : .month, for: now) else { return ProxyTrafficTotal() }
        return buckets.filter { interval.contains($0.start) && $0.start < interval.end }.reduce(ProxyTrafficTotal()) { $0 + $1.total }
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let value = max(0, Int(seconds)), hours = value / 3600, minutes = value % 3600 / 60
        return (hours > 0 ? String(format: "%02d:", hours) : "") + String(format: "%02d:%02d", minutes, value % 60)
    }
    static func bytes(_ count: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: count, countStyle: .decimal)
    }
    static func rate(_ count: Double) -> (String, String) {
        if count >= 1_000_000 { return (String(format: "%.2f", count / 1_000_000), "MB/s") }
        if count >= 1_000 { return (String(format: "%.1f", count / 1_000), "KB/s") }
        return (String(format: "%.0f", count), "B/s")
    }
}

// Opening the screen restores historical totals, not historical alerts. A new
// tunnel session can report the same failure again, but each snapshot reports once.
struct ProxyTrafficErrorReporter {
    private var observed = false
    private var reported: (sessionID: UUID, message: String)?

    mutating func message(from ledger: ProxyTrafficLedger, active: Bool) -> String? {
        let historical = !observed && !active
        observed = true
        guard let message = ledger.error else { reported = nil; return nil }
        guard reported?.sessionID != ledger.sessionID || reported?.message != message else { return nil }
        reported = (ledger.sessionID, message)
        return historical ? nil : message
    }
}
