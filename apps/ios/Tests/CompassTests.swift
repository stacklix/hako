import Foundation

@main struct CompassTests {
    static func main() {
        let headingTime = Date(timeIntervalSince1970: 1_800_000_000)
        func headingSample(magnetic: Double = 42, trueNorth: Double = 40, accuracy: Double = 8,
                           timestamp: Date? = nil) -> CompassHeadingSample {
            CompassHeadingSample(magneticDegrees: magnetic, trueDegrees: trueNorth,
                accuracy: accuracy, timestamp: timestamp ?? headingTime)
        }
        func selected(_ sample: CompassHeadingSample, reference: CompassNorthReference = .trueNorth,
                      hasLocation: Bool = true) -> CompassHeadingReading? {
            sample.reading(reference: reference, hasLocation: hasLocation, now: headingTime,
                requestedAt: headingTime.addingTimeInterval(-5))
        }
        precondition(selected(headingSample())?.degrees == 40)
        precondition(selected(headingSample(), reference: .magneticNorth, hasLocation: false)?.degrees == 42)
        precondition(selected(headingSample(), hasLocation: false) == nil)
        precondition(selected(headingSample(trueNorth: 0))?.degrees == 0, "Due true north is valid")
        for invalid in [-1.0, 360, .nan, .infinity] {
            precondition(selected(headingSample(trueNorth: invalid)) == nil, "Never substitute magnetic north")
            precondition(selected(headingSample(trueNorth: invalid), reference: .magneticNorth)?.degrees == 42)
            precondition(selected(headingSample(magnetic: invalid), reference: .magneticNorth) == nil)
        }
        precondition(selected(headingSample(accuracy: -1)) == nil)
        precondition(selected(headingSample(timestamp: headingTime.addingTimeInterval(-11))) == nil)
        precondition(selected(headingSample(timestamp: headingTime.addingTimeInterval(-7))) == nil)
        precondition(selected(headingSample(timestamp: headingTime.addingTimeInterval(6))) == nil)
        func tilt(_ x: Double, _ y: Double, _ z: Double, timestamp: TimeInterval = 1_000,
                  requestedAt: TimeInterval = 999) -> CompassTiltReading? {
            CompassTiltReading(gravityX: x, gravityY: y, gravityZ: z, sensorTimestamp: timestamp,
                nowUptime: 1_001, requestedAtUptime: requestedAt)
        }
        for z in [-1.0, 1] {
            let flat = tilt(0, 0, z)!
            precondition(flat.pitchText == "0.0°" && flat.rollText == "0.0°")
            precondition(flat.pitchDirection == "水平" && flat.rollDirection == "水平")
        }
        let topUp = tilt(0, -0.5, -sqrt(3)/2)!
        precondition(topUp.pitchDegrees == 30 && topUp.rollDegrees == 0)
        precondition(topUp.pitchText == "+30.0°" && topUp.pitchDirection == "顶部抬起")
        let bottomUp = tilt(0, 0.5, -sqrt(3)/2)!
        precondition(bottomUp.pitchText == "−30.0°" && bottomUp.pitchDirection == "底部抬起" && bottomUp.rollDegrees == 0)
        let rightUp = tilt(-0.5, 0, -sqrt(3)/2)!
        precondition(rightUp.rollDegrees == 30 && rightUp.pitchDegrees == 0)
        precondition(rightUp.rollText == "+30.0°" && rightUp.rollDirection == "右侧抬起")
        let leftUp = tilt(0.5, 0, -sqrt(3)/2)!
        precondition(leftUp.rollText == "−30.0°" && leftUp.rollDirection == "左侧抬起" && leftUp.pitchDegrees == 0)
        precondition(tilt(1, 0, 0)?.rollDegrees == -90 && tilt(1, 0, 0)?.pitchDegrees == 0)
        precondition(tilt(0, -1, 0)?.pitchDegrees == 90 && tilt(0, -1, 0)?.rollDegrees == 0)
        precondition(tilt(0, 1, 0)?.pitchDegrees == -90 && tilt(-1, 0, 0)?.rollDegrees == 90)
        let diagonal = tilt(-1, -1, -sqrt(2))!
        precondition(diagonal.pitchDegrees == 30 && diagonal.rollDegrees == 30)
        precondition(tilt(-0.5, 0, sqrt(3)/2) == rightUp, "Flipping the screen normal must not invert edge elevation")
        precondition(tilt(-5, 0, -5*sqrt(3)) == rightUp, "Gravity magnitude must not change inclination")
        precondition(tilt(-1, -1, 0)?.pitchDegrees == 45 && tilt(-1, -1, 0)?.rollDegrees == 45)
        let nearFlat = tilt(0.000001, -0.000001, -1)!
        precondition(nearFlat.pitchText == "0.0°" && nearFlat.rollText == "0.0°", "Do not display a signed zero")
        // Landscape view axes swap the affected edge: an upward screen y axis is still 'top'.
        precondition(tilt(-0.5, 0, -sqrt(3)/2)?.pitchDegrees == topUp.rollDegrees)
        precondition(tilt(-0.5, 0, -sqrt(3)/2)?.rollDegrees == topUp.pitchDegrees)
        precondition(tilt(0, 0, 0) == nil)
        precondition(tilt(.nan, 0, -1) == nil && tilt(0, .infinity, -1) == nil)
        precondition(tilt(0, 0, .nan) == nil)
        precondition(tilt(Double.greatestFiniteMagnitude, Double.greatestFiniteMagnitude, 0) == nil)
        precondition(tilt(0, 0, -1, timestamp: 990) == nil)
        precondition(tilt(0, 0, -1, timestamp: 1_003) == nil)
        precondition(tilt(0, 0, -1, timestamp: .nan) == nil)
        precondition(tilt(0, 0, -1, requestedAt: 1_010) == nil)
        let pressureTime = Date(timeIntervalSince1970: 1_800_000_000)
        let pressure = CompassPressureReading(kilopascals: 101.3, sensorTimestamp: 1_000,
            nowUptime: 1_001, requestedAtUptime: 999, timestamp: pressureTime)!
        precondition(abs(pressure.hectopascals - 1_013) < 0.000001 && pressure.text == "1013.0")
        for (hectopascals, expected) in [(1_013.25, "100.00"), (1_023.0, "100.96"),
                                        (800.0, "78.95"), (1_100.0, "108.56")] {
            let reading = CompassPressureReading(kilopascals: hectopascals / 10, sensorTimestamp: 1_000,
                nowUptime: 1_001, requestedAtUptime: 999, timestamp: pressureTime)!
            precondition(reading.percentageText == expected, "Pressure percentage must use the fixed standard baseline without a 100% cap")
            precondition(reading.timestamp == pressureTime)
        }
        let roundedPressure = CompassPressureReading(kilopascals: 101.3304, sensorTimestamp: 1_000,
            nowUptime: 1_001, requestedAtUptime: 999, timestamp: pressureTime)!
        precondition(roundedPressure.text == "1013.3")
        precondition(roundedPressure.percentageText == "100.01", "Percentage must use the unrounded sensor value")
        for value in [0.0, -1, .nan, .infinity, Double.greatestFiniteMagnitude] {
            precondition(CompassPressureReading(kilopascals: value, sensorTimestamp: 1_000,
                nowUptime: 1_001, requestedAtUptime: 999, timestamp: pressureTime) == nil)
        }
        precondition(CompassPressureReading(kilopascals: 100, sensorTimestamp: 900,
            nowUptime: 1_001, requestedAtUptime: 999, timestamp: pressureTime) == nil)
        precondition(CompassPressureReading(kilopascals: 100, sensorTimestamp: 1_000,
            nowUptime: 1_001, requestedAtUptime: 1_010, timestamp: pressureTime) == nil)
        precondition(CompassPressureReading(kilopascals: 100, sensorTimestamp: 1_010,
            nowUptime: 1_001, requestedAtUptime: 999, timestamp: pressureTime) == nil)
        let place = CompassPlaceName(city: "深圳市", district: "南山区", region: "广东省", country: "中国", approximate: false)!
        precondition(place.title == "深圳市 · 南山区" && place.context == "广东省 · 中国")
        let municipality = CompassPlaceName(city: " 上海市 ", district: "浦东新区", region: "上海市", country: "中国", approximate: false)!
        precondition(municipality.title == "上海市 · 浦东新区" && municipality.context == "中国")
        let coarsePlace = CompassPlaceName(city: "深圳市", district: "南山区", region: "广东省", country: "中国", approximate: true)!
        precondition(coarsePlace.title == "深圳市" && !coarsePlace.title.contains("南山"))
        precondition(CompassPlaceName(city: " ", district: nil, region: "广东省", country: "中国", approximate: false)?.title == "广东省")
        precondition(CompassPlaceName(city: "上海市", district: "上海市", region: "上海市", country: nil, approximate: false)?.title == "上海市")
        precondition(CompassPlaceName(city: nil, district: nil, region: nil, country: nil, approximate: false) == nil)
        let lookupNow = Date(timeIntervalSince1970: 1_800_000_000)
        precondition(CompassPlaceLookupPolicy.shouldRequest(lastAttempt: nil, lastSuccess: nil, distance: 0, force: false, now: lookupNow))
        precondition(!CompassPlaceLookupPolicy.shouldRequest(lastAttempt: lookupNow.addingTimeInterval(-10), lastSuccess: nil, distance: 600, force: true, now: lookupNow))
        precondition(CompassPlaceLookupPolicy.shouldRequest(lastAttempt: lookupNow.addingTimeInterval(-60), lastSuccess: nil, distance: 0, force: false, now: lookupNow))
        precondition(!CompassPlaceLookupPolicy.shouldRequest(lastAttempt: lookupNow.addingTimeInterval(-60), lastSuccess: lookupNow.addingTimeInterval(-60), distance: 100, force: false, now: lookupNow))
        precondition(CompassPlaceLookupPolicy.shouldRequest(lastAttempt: lookupNow.addingTimeInterval(-60), lastSuccess: lookupNow.addingTimeInterval(-60), distance: 500, force: false, now: lookupNow))
        precondition(CompassPlaceLookupPolicy.shouldRequest(lastAttempt: lookupNow.addingTimeInterval(-600), lastSuccess: lookupNow.addingTimeInterval(-600), distance: 0, force: false, now: lookupNow))
        precondition(CompassPlaceLookupPolicy.mayUseResult(distance: 500, requestedApproximate: false, currentApproximate: false))
        precondition(!CompassPlaceLookupPolicy.mayUseResult(distance: 1_001, requestedApproximate: false, currentApproximate: false))
        precondition(!CompassPlaceLookupPolicy.mayUseResult(distance: 0, requestedApproximate: false, currentApproximate: true))
        precondition(!CompassPlaceLookupPolicy.mayUseResult(distance: .nan, requestedApproximate: false, currentApproximate: false))
        precondition(CompassLocationState.locating.showsReadings(hasLocation: false), "First fix uses the same reading layout with empty values")
        precondition(CompassLocationState.locating.showsReadings(hasLocation: true), "Refresh must retain the last reading layout")
        precondition(CompassLocationState.ready.showsReadings(hasLocation: true))
        precondition(CompassLocationState.failed("timeout").showsReadings(hasLocation: true), "Refresh errors retain the last fix")
        precondition(!CompassLocationState.failed("timeout").showsReadings(hasLocation: false))
        for state in [CompassLocationState.needsPermission, .denied, .restricted, .servicesDisabled] {
            precondition(!state.showsReadings(hasLocation: true), "Permission changes must not expose an old fix")
            precondition(!state.allowsRefresh)
        }
        precondition(CompassLocationState.locating.allowsRefresh && CompassLocationState.ready.allowsRefresh,
                     "The refresh button must not flash disabled during a refresh")
        for (degrees, direction) in [(0.0, "北"), (22.49, "北"), (22.5, "东北"), (90, "东"),
                                     (135, "东南"), (180, "南"), (225, "西南"), (270, "西"), (315, "西北"), (359.8, "北")] {
            precondition(CompassHeadingReading(degrees: degrees, accuracy: 8)?.direction == direction)
        }
        precondition(CompassHeadingReading(degrees: 359.8, accuracy: 0)?.roundedDegrees == 0)
        for invalid in [-1.0, 360, .nan, .infinity] {
            precondition(CompassHeadingReading(degrees: invalid, accuracy: 8) == nil)
        }
        for invalid in [-1.0, .nan, .infinity] {
            precondition(CompassHeadingReading(degrees: 42, accuracy: invalid) == nil)
        }
        precondition(CompassHeadingReading(degrees: 1, accuracy: 5)!.rotation(after: 359) == 361)
        precondition(CompassHeadingReading(degrees: 359, accuracy: 5)!.rotation(after: 1) == -1)
        precondition(CompassHeadingReading(degrees: 1, accuracy: 5)!.rotation(after: -1) == 1)
        precondition(CompassHeadingReading(degrees: 1, accuracy: 5)!.rotation(after: 719) == 721)
        let beijing = CompassCoordinate(latitude: 39.9042, longitude: 116.4074)
        precondition(beijing.displayed(in: .wgs84) == beijing)
        let converted = beijing.displayed(in: .gcj02)!
        precondition(abs(converted.latitude - 39.905603343) < 0.00000001)
        precondition(abs(converted.longitude - 116.413642253) < 0.00000001)
        precondition(CompassCoordinate(latitude: -33.8688, longitude: 151.2093).displayed(in: .gcj02) == nil)
        precondition(CompassCoordinate(latitude: 91, longitude: 0).displayed(in: .wgs84) == nil)
        precondition(CompassCoordinate(latitude: .nan, longitude: 0).displayed(in: .wgs84) == nil)
        let southern = CompassCoordinate(latitude: -33.8688, longitude: -70.6693)
        precondition(southern.latitudeText(format: .degreesMinutesSeconds, approximate: false) == "33°52′08″ S")
        precondition(southern.longitudeText(format: .degreesMinutesSeconds, approximate: false) == "70°40′09″ W")
        precondition(beijing.latitudeText(format: .degreesMinutesSeconds, approximate: true) == "39°54′ N")
        let screenshot = CompassCoordinate(latitude: 22 + 32.0/60 + 33.0/3600, longitude: 113 + 55.0/60 + 18.0/3600)
        precondition(screenshot.latitudeText(format: .degreesMinutesSeconds, approximate: false) == "22°32′33″ N")
        precondition(screenshot.longitudeText(format: .degreesMinutesSeconds, approximate: false) == "113°55′18″ E")
        precondition(screenshot.latitudeText(format: .decimalDegrees, approximate: false) == "22.542500° N")
        precondition(screenshot.longitudeText(format: .decimalDegrees, approximate: false) == "113.921667° E")
        precondition(southern.latitudeText(format: .decimalDegrees, approximate: false) == "33.868800° S")
        precondition(southern.longitudeText(format: .decimalDegrees, approximate: false) == "70.669300° W")
        precondition(beijing.latitudeText(format: .decimalDegrees, approximate: true) == "39.90° N")
        precondition(beijing.longitudeText(format: .decimalDegrees, approximate: true) == "116.41° E")
        precondition(CompassCoordinate(latitude: .nan, longitude: 0).latitudeText(format: .decimalDegrees, approximate: false) == "—")
        let minuteCarry = CompassCoordinate(latitude: 12 + 34.0/60 + 59.75/3600, longitude: 0)
        precondition(minuteCarry.latitudeText(format: .degreesMinutesSeconds, approximate: false) == "12°35′00″ N")
        let degreeCarry = CompassCoordinate(latitude: 12 + 59.0/60 + 59.75/3600, longitude: 179 + 59.0/60 + 59.75/3600)
        precondition(degreeCarry.latitudeText(format: .degreesMinutesSeconds, approximate: false) == "13°00′00″ N")
        precondition(degreeCarry.longitudeText(format: .degreesMinutesSeconds, approximate: false) == "180°00′00″ E")
        precondition(CompassCoordinate(latitude: -90, longitude: -180).latitudeText(format: .degreesMinutesSeconds, approximate: false) == "90°00′00″ S")
        precondition(CompassCoordinate(latitude: -90, longitude: -180).longitudeText(format: .degreesMinutesSeconds, approximate: false) == "180°00′00″ W")
        precondition(CompassCoordinate(latitude: 0, longitude: 0).latitudeText(format: .degreesMinutesSeconds, approximate: false) == "0°00′00″ N")
        precondition(CompassCoordinate(latitude: .nan, longitude: 0).latitudeText(format: .degreesMinutesSeconds, approximate: false) == "—")
        precondition(degreeCarry.latitudeText(format: .degreesMinutesSeconds, approximate: true) == "13°00′ N")
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        func sample(accuracy: Double = 8, altitude: Double = -12.3, vertical: Double = 5,
                    timestamp: Date? = nil, approximate: Bool = false) -> CompassLocationReading? {
            CompassLocationReading(coordinate: beijing, horizontalAccuracy: accuracy, altitude: altitude,
                verticalAccuracy: vertical, timestamp: timestamp ?? now, approximate: approximate,
                now: now, requestedAt: now.addingTimeInterval(-5))
        }
        let location = sample()!
        precondition(location.altitude == -12.3, "Below-sea-level altitudes remain valid")
        precondition(sample(accuracy: -1) == nil && sample(accuracy: .nan) == nil)
        precondition(sample(timestamp: now.addingTimeInterval(-60)) == nil, "Stale fixes must not become current")
        precondition(sample(timestamp: now.addingTimeInterval(-7)) == nil, "Reject fixes preceding a refresh")
        precondition(sample(timestamp: now.addingTimeInterval(10)) == nil)
        for vertical in [0.0, -1, .nan, .infinity] {
            precondition(sample(vertical: vertical)!.altitude == nil)
            precondition(sample(vertical: vertical)!.verticalAccuracy == nil)
        }
        precondition(sample(altitude: .nan)!.altitude == nil)
        let approximate = sample(approximate: true)!
        precondition(approximate.altitude == nil && approximate.verticalAccuracy == nil)
        let east = CompassHeadingReading(degrees: 90, accuracy: 8)!
        let copied = location.copyText(system: .gcj02, format: .degreesMinutesSeconds, reference: .magneticNorth, heading: east, pressure: nil)!
        precondition(copied.contains("磁方位角：90° 东") && copied.contains("GCJ‑02（近似转换）"))
        let trueCopy = location.copyText(system: .wgs84, format: .degreesMinutesSeconds,
            reference: .trueNorth, heading: east, pressure: nil)!
        precondition(trueCopy.contains("方位参考：真北") && trueCopy.contains("真方位角：90° 东") && !trueCopy.contains("磁方位角"))
        let noTrueCopy = location.copyText(system: .wgs84, format: .degreesMinutesSeconds,
            reference: .trueNorth, heading: nil, pressure: nil)!
        precondition(noTrueCopy.contains("方位参考：真北") && noTrueCopy.contains("方位：不可用") && !noTrueCopy.contains("磁方位角"))
        precondition(copied.contains("39°54′20″ N") && copied.contains("116°24′49″ E"))
        precondition(copied.contains("-12.3 米（相对平均海平面）"))
        let decimalCopy = location.copyText(system: .gcj02, format: .decimalDegrees, reference: .magneticNorth, heading: east, pressure: nil)!
        precondition(decimalCopy.contains("39.905603° N") && decimalCopy.contains("116.413642° E"))
        let withPressure = location.copyText(system: .wgs84, format: .decimalDegrees, reference: .magneticNorth, heading: east, pressure: pressure)!
        precondition(withPressure.contains("气压：1013.0 hPa") && withPressure.contains("气压更新时间："))
        precondition(withPressure.contains("相对标准海平面：99.98%") && withPressure.contains("气压基准：1013.25 hPa = 100%"))
        precondition(decimalCopy.contains("相对标准海平面：不可用"))
        precondition(decimalCopy.contains("气压：不可用"))
        precondition(!decimalCopy.contains("39°54′20″"), "Copy must follow the selected format")
        precondition(location.coordinate == beijing, "Formatting must not modify the source coordinate")
        let noHeading = sample(vertical: -1)!.copyText(system: .wgs84, format: .degreesMinutesSeconds, reference: .magneticNorth, heading: nil, pressure: nil)!
        precondition(noHeading.contains("方位：不可用") && noHeading.contains("海拔：不可用"))
        let coarse = approximate.copyText(system: .wgs84, format: .degreesMinutesSeconds, reference: .magneticNorth, heading: east, pressure: nil)!
        precondition(coarse.contains("39°54′ N") && !coarse.contains("39°54′15″") && coarse.contains("大致位置"))
        let coarseDecimal = approximate.copyText(system: .wgs84, format: .decimalDegrees, reference: .magneticNorth, heading: east, pressure: nil)!
        precondition(coarseDecimal.contains("39.90° N") && !coarseDecimal.contains("39.904200") && coarseDecimal.contains("大致位置"))
        let elsewhere = CompassLocationReading(coordinate: southern, horizontalAccuracy: 8, altitude: 3,
            verticalAccuracy: 5, timestamp: now, approximate: false, now: now, requestedAt: now)!
        for format in CompassCoordinateFormat.allCases {
            precondition(elsewhere.copyText(system: .gcj02, format: format, reference: .magneticNorth, heading: east, pressure: nil) == nil)
        }
        precondition(CompassPresentation.distance(8.1) == "± 9 米")
        precondition(CompassPresentation.distance(3000) == "± 3.0 公里")
        print("Compass: true/magnetic north, tilt, north wrap, coordinate transform, freshness, precision and clipboard passed")
    }

}
