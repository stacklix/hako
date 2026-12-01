import Foundation

struct MihomoResetSchedule: Codable, Equatable, Sendable {
    var day: Int
    var hour = 0
    var minute = 0

    static func parse(day input: String, hour: Int, minute: Int) throws -> Self {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, input.utf8.allSatisfy({ (48...57).contains($0) }), let day = Int(input) else {
            throw MihomoFailure(message: "请填写每月重置日（1至31）。")
        }
        return try Self(day: day, hour: hour, minute: minute).validated()
    }

    func validated() throws -> Self {
        guard (1...31).contains(day), (0...23).contains(hour), (0...59).contains(minute) else {
            throw MihomoFailure(message: "重置日须为1至31日，时间须为有效的小时和分钟。")
        }
        return self
    }
    var description: String { "每月\(day)日 " + String(format: "%02d:%02d", hour, minute) }

    func cycle(at now: Date, calendar: Calendar) -> DateInterval? {
        guard (try? validated()) != nil, now.timeIntervalSince1970.isFinite,
              (0...253_402_300_799).contains(now.timeIntervalSince1970),
              let month = calendar.dateInterval(of: .month, for: now) else { return nil }
        func boundary(_ month: Date) -> Date? {
            guard let days = calendar.range(of: .day, in: .month, for: month) else { return nil }
            var components = calendar.dateComponents([.era, .year, .month], from: month)
            components.day = min(day, days.count)
            components.hour = hour; components.minute = minute; components.second = 0
            return calendar.date(from: components)
        }
        guard let current = boundary(month.start) else { return nil }
        if now >= current {
            guard let nextMonth = calendar.date(byAdding: .month, value: 1, to: month.start),
                  let end = boundary(nextMonth), end > current else { return nil }
            return DateInterval(start: current, end: end)
        }
        guard let previousMonth = calendar.date(byAdding: .month, value: -1, to: month.start),
              let start = boundary(previousMonth), current > start else { return nil }
        return DateInterval(start: start, end: current)
    }
}

struct MihomoResetPreferences: Codable, Equatable {
    var schedules: [String: [String: MihomoResetSchedule]] = [:]

    func schedule(connectionID: String, profileID: String) -> MihomoResetSchedule? {
        schedules[connectionID]?[profileID]
    }
    mutating func set(_ schedule: MihomoResetSchedule?, connectionID: String, profileID: String) throws {
        guard !connectionID.isEmpty, !profileID.isEmpty else { throw MihomoFailure(message: "请先选择实例和订阅。") }
        var profiles = schedules[connectionID] ?? [:]
        profiles[profileID] = try schedule?.validated()
        schedules[connectionID] = profiles.isEmpty ? nil : profiles
    }
    func validated() throws -> Self {
        for (connection, profiles) in schedules {
            guard !connection.isEmpty else { throw MihomoFailure(message: "重置设置中的实例标识无效。") }
            for (profile, schedule) in profiles {
                guard !profile.isEmpty else { throw MihomoFailure(message: "重置设置中的订阅标识无效。") }
                _ = try schedule.validated()
            }
        }
        return self
    }
}
