import Foundation

struct MihomoSubscriptionUsage {
    let totalBytes: Double?
    let remainingBytes: Double?
    let expiration: Date?
    let now: Date
    let cycle: DateInterval?

    init(profile: MihomoProfile, now: Date, schedule: MihomoResetSchedule? = nil, calendar: Calendar? = nil) {
        self.now = now
        var monthCalendar = calendar ?? Calendar(identifier: .gregorian)
        if calendar == nil { monthCalendar.timeZone = .current }
        cycle = schedule?.cycle(at: now, calendar: monthCalendar)
        let info = profile.raw["subscriptionInfo"]
        if let total = info["total"].number, total.isFinite, total > 0,
           let upload = info["upload"].number, upload.isFinite, upload >= 0,
           let download = info["download"].number, download.isFinite, download >= 0,
           (upload + download).isFinite {
            totalBytes = total
            remainingBytes = max(0, total - upload - download)
        } else { totalBytes = nil; remainingBytes = nil }
        if let timestamp = info["expire"].number, timestamp.isFinite, timestamp > 0,
           timestamp <= 253_402_300_799 {
            expiration = Date(timeIntervalSince1970: timestamp)
        } else { expiration = nil }
    }
    var remainingFraction: Double? {
        guard let remainingBytes, let totalBytes else { return nil }
        return min(1, max(0, remainingBytes / totalBytes))
    }
    var remainingTime: TimeInterval? {
        guard let cycle else { return nil }
        let end = expiration.map { min($0, cycle.end) } ?? cycle.end
        return max(0, end.timeIntervalSince(now))
    }
    var resetDate: Date? { cycle?.end }
    // The current Control API exposes quota and expiry, but no reset schedule.
    // Only an explicitly configured schedule supplies the cycle; never infer it from expiry or updatedAt.
    var remainingTimeFraction: Double? {
        guard let remainingTime, let cycle, cycle.duration > 0 else { return nil }
        return min(1, max(0, remainingTime / cycle.duration))
    }
    var countdown: String {
        guard let remainingTime, remainingTime < Double(Int.max / 2) else { return "未提供" }
        guard remainingTime > 0 else { return "已到期" }
        let seconds = Int(remainingTime)
        if seconds >= 86400 {
            let days = seconds / 86400, hours = seconds % 86400 / 3600
            return hours > 0 ? "\(days)天 \(hours)小时" : "\(days)天"
        }
        if seconds >= 3600 {
            let hours = seconds / 3600, minutes = seconds % 3600 / 60
            return minutes > 0 ? "\(hours)小时 \(minutes)分钟" : "\(hours)小时"
        }
        return seconds >= 60 ? "\(seconds / 60)分钟" : "不足1分钟"
    }
}
