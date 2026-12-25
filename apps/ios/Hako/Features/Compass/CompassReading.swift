import Foundation

enum CompassLocationState: Equatable {
    case needsPermission, denied, restricted, servicesDisabled, locating, ready
    case failed(String)

    func showsReadings(hasLocation: Bool) -> Bool {
        switch self {
        case .locating, .ready: true
        case .failed: hasLocation
        case .needsPermission, .denied, .restricted, .servicesDisabled: false
        }
    }

    var allowsRefresh: Bool {
        switch self {
        case .locating, .ready, .failed: true
        default: false
        }
    }
}

enum CompassHeadingState: Equatable {
    case waiting, ready, unavailable, unsupported
}

enum CompassNorthReference: String, CaseIterable, Identifiable {
    case trueNorth, magneticNorth

    static let storageKey = "hako.compass.northReference"
    var id: Self { self }
    var title: String { self == .trueNorth ? "真北" : "磁北" }
    var angleTitle: String { self == .trueNorth ? "真方位角" : "磁方位角" }
    var explanation: String { self == .trueNorth ? "地理北方向 · 需要有效定位" : "地磁北方向" }
}

struct CompassHeadingSample {
    let magneticDegrees: Double
    let trueDegrees: Double
    let accuracy: Double
    let timestamp: Date

    func reading(reference: CompassNorthReference, hasLocation: Bool,
                 now: Date, requestedAt: Date) -> CompassHeadingReading? {
        let age = now.timeIntervalSince(timestamp)
        guard age.isFinite, age >= -5, age <= 10, timestamp >= requestedAt.addingTimeInterval(-1),
              reference == .magneticNorth || hasLocation else { return nil }
        return CompassHeadingReading(degrees: reference == .trueNorth ? trueDegrees : magneticDegrees, accuracy: accuracy)
    }
}

enum CompassTiltState: Equatable {
    case waiting, ready, unsupported, unavailable
}

struct CompassTiltReading: Equatable {
    let pitchDegrees: Double
    let rollDegrees: Double

    init?(gravityX: Double, gravityY: Double, gravityZ: Double, sensorTimestamp: TimeInterval,
          nowUptime: TimeInterval, requestedAtUptime: TimeInterval) {
        let age = nowUptime - sensorTimestamp
        let length = hypot(hypot(gravityX, gravityY), gravityZ)
        guard gravityX.isFinite, gravityY.isFinite, gravityZ.isFinite,
              length.isFinite, length > 0, sensorTimestamp.isFinite, sensorTimestamp >= 0,
              age.isFinite, age >= -1, age <= 5, sensorTimestamp >= requestedAtUptime - 1 else { return nil }
        // Inclination of each screen axis to horizontal, not a heading-dependent Euler rotation.
        // Gravity points down: negative y means the top edge is raised; negative x means the right edge is raised.
        func roundedDegrees(_ radians: Double) -> Double {
            let value = (radians * 180 / .pi * 10).rounded() / 10
            return value == 0 ? 0 : value
        }
        pitchDegrees = roundedDegrees(atan2(-gravityY, hypot(gravityX, gravityZ)))
        rollDegrees = roundedDegrees(atan2(-gravityX, hypot(gravityY, gravityZ)))
    }

    var pitchText: String { Self.signedText(pitchDegrees) }
    var rollText: String { Self.signedText(rollDegrees) }
    var pitchDirection: String { pitchDegrees == 0 ? "水平" : pitchDegrees > 0 ? "顶部抬起" : "底部抬起" }
    var rollDirection: String { rollDegrees == 0 ? "水平" : rollDegrees > 0 ? "右侧抬起" : "左侧抬起" }

    private static func signedText(_ value: Double) -> String {
        (value > 0 ? "+" : value < 0 ? "−" : "") + CompassPresentation.number(abs(value), decimals: 1) + "°"
    }
}

enum CompassPressureState: Equatable {
    case waiting, ready, unsupported, denied, restricted, failed

    var explanation: String {
        switch self {
        case .waiting, .ready: "设备气压计 · 当前环境气压"
        case .unsupported: "此设备不支持气压读取"
        case .denied: "未允许运动与健身访问"
        case .restricted: "气压读取受系统限制"
        case .failed: "暂时无法读取气压"
        }
    }
}

struct CompassPressureReading: Equatable {
    static let standardSeaLevelHectopascals = 1_013.25
    static var standardSeaLevelText: String { CompassPresentation.number(standardSeaLevelHectopascals, decimals: 2) }

    let hectopascals: Double
    let timestamp: Date

    init?(kilopascals: Double, sensorTimestamp: TimeInterval, nowUptime: TimeInterval,
          requestedAtUptime: TimeInterval, timestamp: Date) {
        let value = kilopascals * 10 // Core Motion reports kPa; 1 kPa = 10 hPa.
        let age = nowUptime - sensorTimestamp
        guard value.isFinite, value > 0, sensorTimestamp.isFinite, sensorTimestamp >= 0,
              age.isFinite, age >= -1, age <= 10,
              sensorTimestamp >= requestedAtUptime - 1 else { return nil }
        hectopascals = value
        self.timestamp = timestamp
    }

    var text: String { CompassPresentation.number(hectopascals, decimals: 1) }
    var standardSeaLevelPercentage: Double { hectopascals / Self.standardSeaLevelHectopascals * 100 }
    var percentageText: String { CompassPresentation.number(standardSeaLevelPercentage, decimals: 2) }
}

struct CompassPlaceName: Equatable {
    let title: String
    let context: String?

    init?(city: String?, district: String?, region: String?, country: String?, approximate: Bool) {
        func clean(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        func unique(_ values: [String?]) -> [String] {
            var seen = Set<String>()
            return values.compactMap { $0 }.filter { seen.insert($0).inserted }
        }
        let city = clean(city), district = approximate ? nil : clean(district)
        let region = clean(region), country = clean(country)
        var main = unique([city, district])
        if main.isEmpty { main = unique([region ?? country]) }
        guard !main.isEmpty else { return nil }
        title = main.joined(separator: " · ")
        let remaining = unique([region, country]).filter { !main.contains($0) }
        context = remaining.isEmpty ? nil : remaining.joined(separator: " · ")
    }
}

struct CompassPlaceReading: Equatable {
    let name: CompassPlaceName
    let coordinate: CompassCoordinate
    let approximate: Bool
}

enum CompassPlaceLookupPolicy {
    static func mayUseResult(distance: Double, requestedApproximate: Bool, currentApproximate: Bool) -> Bool {
        distance.isFinite && distance >= 0 && distance <= 1_000 && requestedApproximate == currentApproximate
    }

    static func shouldRequest(lastAttempt: Date?, lastSuccess: Date?, distance: Double,
                              force: Bool, now: Date) -> Bool {
        guard let lastAttempt else { return true }
        guard now.timeIntervalSince(lastAttempt) >= 60 else { return false }
        guard let lastSuccess else { return true }
        return force || distance >= 500 || now.timeIntervalSince(lastSuccess) >= 600
    }
}

enum CompassCoordinateSystem: String, CaseIterable, Identifiable {
    case wgs84 = "WGS‑84"
    case gcj02 = "GCJ‑02"
    var id: Self { self }
}

enum CompassCoordinateFormat: String, CaseIterable, Identifiable {
    case degreesMinutesSeconds, decimalDegrees

    static let storageKey = "hako.compass.coordinateFormat"
    var id: Self { self }
    var title: String {
        switch self {
        case .degreesMinutesSeconds: "度分秒"
        case .decimalDegrees: "十进制度"
        }
    }
    var example: String {
        switch self {
        case .degreesMinutesSeconds: "22°32′33″ N"
        case .decimalDegrees: "22.542500° N"
        }
    }
}

struct CompassCoordinate: Equatable {
    let latitude: Double
    let longitude: Double

    var isValid: Bool {
        latitude.isFinite && longitude.isFinite && (-90...90).contains(latitude) && (-180...180).contains(longitude)
    }

    func displayed(in system: CompassCoordinateSystem) -> CompassCoordinate? {
        guard isValid else { return nil }
        return system == .wgs84 ? self : approximateGCJ02
    }

    // A forward, approximate coordinate transform, not a geographic boundary test.
    // Outside the transform's numeric domain, do not label WGS-84 values as GCJ-02.
    private var approximateGCJ02: CompassCoordinate? {
        guard (72.004...137.8347).contains(longitude), (0.8293...55.8271).contains(latitude) else { return nil }
        let x = longitude - 105, y = latitude - 35
        var dLat = -100 + 2*x + 3*y + 0.2*y*y + 0.1*x*y + 0.2*sqrt(abs(x))
        dLat += (20*sin(6*x * .pi) + 20*sin(2*x * .pi)) * 2/3
        dLat += (20*sin(y * .pi) + 40*sin(y/3 * .pi)) * 2/3
        dLat += (160*sin(y/12 * .pi) + 320*sin(y * .pi/30)) * 2/3
        var dLon = 300 + x + 2*y + 0.1*x*x + 0.1*x*y + 0.1*sqrt(abs(x))
        dLon += (20*sin(6*x * .pi) + 20*sin(2*x * .pi)) * 2/3
        dLon += (20*sin(x * .pi) + 40*sin(x/3 * .pi)) * 2/3
        dLon += (150*sin(x/12 * .pi) + 300*sin(x/30 * .pi)) * 2/3
        let a = 6_378_245.0, eccentricity = 0.00669342162296594323
        let radians = latitude * .pi / 180
        let magic = 1 - eccentricity * pow(sin(radians), 2), root = sqrt(magic)
        dLat = dLat * 180 / ((a * (1 - eccentricity)) / (magic * root) * .pi)
        dLon = dLon * 180 / (a / root * cos(radians) * .pi)
        return CompassCoordinate(latitude: latitude + dLat, longitude: longitude + dLon)
    }

    func latitudeText(format: CompassCoordinateFormat, approximate: Bool) -> String {
        guard isValid else { return "—" }
        return CompassPresentation.angle(latitude, format: format, approximate: approximate) + " " + (latitude < 0 ? "S" : "N")
    }
    func longitudeText(format: CompassCoordinateFormat, approximate: Bool) -> String {
        guard isValid else { return "—" }
        return CompassPresentation.angle(longitude, format: format, approximate: approximate) + " " + (longitude < 0 ? "W" : "E")
    }
}

struct CompassHeadingReading: Equatable {
    let degrees: Double
    let accuracy: Double

    init?(degrees: Double, accuracy: Double) {
        guard degrees.isFinite, (0..<360).contains(degrees), accuracy.isFinite, accuracy >= 0 else { return nil }
        self.degrees = degrees
        self.accuracy = accuracy
    }

    var roundedDegrees: Int { Int(degrees.rounded()) % 360 }
    var direction: String {
        ["北", "东北", "东", "东南", "南", "西南", "西", "西北"][Int((degrees + 22.5) / 45) % 8]
    }

    /// Preserve the shortest turn across north, e.g. 359° → 361°, rather than 359° → 1°.
    func rotation(after previous: Double?) -> Double {
        guard let previous, previous.isFinite else { return degrees }
        let normalized = previous.truncatingRemainder(dividingBy: 360)
        var change = (degrees - normalized).truncatingRemainder(dividingBy: 360)
        if change > 180 { change -= 360 }
        if change < -180 { change += 360 }
        return previous + change
    }
}

struct CompassLocationReading: Equatable {
    let coordinate: CompassCoordinate
    let horizontalAccuracy: Double
    let altitude: Double?
    let verticalAccuracy: Double?
    let timestamp: Date
    let approximate: Bool

    init?(coordinate: CompassCoordinate, horizontalAccuracy: Double, altitude: Double,
          verticalAccuracy: Double, timestamp: Date, approximate: Bool, now: Date = .now,
          requestedAt: Date) {
        let age = now.timeIntervalSince(timestamp)
        guard coordinate.isValid, horizontalAccuracy.isFinite, horizontalAccuracy >= 0,
              age.isFinite, age >= -5, age <= 30, timestamp >= requestedAt.addingTimeInterval(-1) else { return nil }
        self.coordinate = coordinate
        self.horizontalAccuracy = horizontalAccuracy
        self.timestamp = timestamp
        self.approximate = approximate
        let validAltitude = !approximate && altitude.isFinite && verticalAccuracy.isFinite && verticalAccuracy > 0
        self.altitude = validAltitude ? altitude : nil
        self.verticalAccuracy = validAltitude ? verticalAccuracy : nil
    }

    func copyText(system: CompassCoordinateSystem, format: CompassCoordinateFormat, reference: CompassNorthReference,
                  heading: CompassHeadingReading?, pressure: CompassPressureReading?) -> String? {
        guard let displayed = coordinate.displayed(in: system) else { return nil }
        let altitudeText = altitude.map { CompassPresentation.number($0, decimals: 1) + " 米（相对平均海平面）" } ?? "不可用"
        return ["指南针", "方位参考：" + reference.title,
                heading.map { "\(reference.angleTitle)：\($0.roundedDegrees)° \($0.direction)" } ?? "方位：不可用",
                heading.map { "方位精度：± \(CompassPresentation.number($0.accuracy, decimals: 0))°" } ?? "方位精度：不可用",
                "坐标系：" + system.rawValue + (system == .gcj02 ? "（近似转换）" : ""),
                "纬度：" + displayed.latitudeText(format: format, approximate: approximate),
                "经度：" + displayed.longitudeText(format: format, approximate: approximate),
                "位置精度：" + (approximate ? "大致位置" : "精确位置"),
                "海拔：" + altitudeText,
                "气压：" + (pressure.map { $0.text + " hPa" } ?? "不可用"),
                "相对标准海平面：" + (pressure.map { $0.percentageText + "%" } ?? "不可用"),
                "气压基准：" + CompassPressureReading.standardSeaLevelText + " hPa = 100%",
                "气压更新时间：" + (pressure.map { $0.timestamp.formatted(date: .numeric, time: .standard) } ?? "不可用"),
                "水平精度：" + CompassPresentation.distance(horizontalAccuracy),
                "垂直精度：" + (verticalAccuracy.map { CompassPresentation.distance($0) } ?? "不可用"),
                "更新时间：" + timestamp.formatted(date: .numeric, time: .standard)].joined(separator: "\n")
    }
}

enum CompassPresentation {
    static func angle(_ value: Double, format: CompassCoordinateFormat, approximate: Bool) -> String {
        if format == .decimalDegrees {
            return number(abs(value), decimals: approximate ? 2 : 6) + "°"
        }
        // Round once before splitting units, so neither minutes nor seconds can become 60.
        if approximate {
            let totalMinutes = Int((abs(value) * 60).rounded())
            return "\(totalMinutes / 60)°" + String(format: "%02d′", totalMinutes % 60)
        }
        let totalSeconds = Int((abs(value) * 3_600).rounded())
        let degrees = totalSeconds / 3_600
        let minutes = totalSeconds / 60 % 60
        let seconds = totalSeconds % 60
        return "\(degrees)°" + String(format: "%02d′%02d″", minutes, seconds)
    }

    static func number(_ value: Double, decimals: Int) -> String {
        String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), decimals, value)
    }
    static func distance(_ meters: Double) -> String {
        if meters >= 1_000 { return "± " + number(meters / 1_000, decimals: 1) + " 公里" }
        return "± " + number(meters.rounded(.up), decimals: 0) + " 米"
    }
}
