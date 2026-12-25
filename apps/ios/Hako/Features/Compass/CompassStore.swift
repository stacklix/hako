import Combine
import CoreLocation
import CoreMotion
import Foundation
import MapKit

// The manager is created on the main actor, so delegate callbacks use its main run loop.
@MainActor final class CompassStore: NSObject, ObservableObject, @preconcurrency CLLocationManagerDelegate {
    @Published private(set) var location: CompassLocationReading?
    @Published private(set) var heading: CompassHeadingReading?
    @Published private(set) var rotation: Double = 0
    @Published private(set) var locationState: CompassLocationState = .needsPermission
    @Published private(set) var headingState: CompassHeadingState = .waiting
    @Published private(set) var place: CompassPlaceReading?
    @Published private(set) var placeLookupFailed = false
    @Published private(set) var pressure: CompassPressureReading?
    @Published private(set) var pressureState: CompassPressureState = .waiting
    @Published private(set) var northReference: CompassNorthReference = .trueNorth
    @Published private(set) var tilt: CompassTiltReading?
    @Published private(set) var tiltState: CompassTiltState = .waiting
    private let manager = CLLocationManager()
    private let altimeter = CMAltimeter()
    private let motionManager = CMMotionManager()
    private var headingSample: CompassHeadingSample?
    private var motionRequestID: UUID?
    private var motionTimeout: Task<Void, Never>?
    private var lastMotionUptime: TimeInterval = 0
    private var active = false
    private var updatingLocation = false
    private var approximate = false
    private var requestedAt = Date.distantPast
    private var startedAt = Date.distantPast
    private var locationTimeout: Task<Void, Never>?
    private var headingTimeout: Task<Void, Never>?
    private var placeTask: Task<Void, Never>?
    private var placeTimeout: Task<Void, Never>?
    private var placeRequest: MKReverseGeocodingRequest?
    private var placeRequestID: UUID?
    private var lastPlaceAttempt: Date?
    private var lastPlaceSuccess: Date?
    private var lastPlaceLocation: CLLocation?
    private var forcePlaceLookup = false
    private var pressureRequestID: UUID?
    private var pressureTimeout: Task<Void, Never>?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
        manager.distanceFilter = 5
        manager.headingFilter = 1
    }

    func start() {
        guard !active else { return }
        active = true
        startedAt = .now
        headingState = CLLocationManager.headingAvailable() ? .waiting : .unsupported
        if headingState == .unsupported { heading = nil }
        if headingState == .waiting {
            manager.startUpdatingHeading()
            headingTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(15)) } catch { return }
                guard let self, self.active, self.headingState == .waiting else { return }
                self.heading = nil
                self.headingSample = nil
                self.headingState = .unavailable
            }
        }
        synchronizeAuthorization()
        startPressureUpdates()
        startTiltUpdates()
    }

    func stop() {
        active = false
        manager.stopUpdatingHeading()
        stopLocation()
        headingTimeout?.cancel()
        cancelPlaceLookup()
        stopPressureUpdates()
        stopTiltUpdates()
        // Keep a coherent last frame while iOS captures the app switcher snapshot.
        // start() refreshes in place without replacing this frame with a loading state.
    }

    func requestPermission() {
        guard active else { return }
        manager.requestWhenInUseAuthorization()
    }

    func setHeadingBody(_ body: any CLBodyIdentifiable) {
        if let current = manager.headingBody, (current as AnyObject) === (body as AnyObject) { return }
        manager.headingBody = body
    }

    func setMotionBody(_ body: any CMBodyIdentifiable) {
        if let current = motionManager.deviceMotionBody, (current as AnyObject) === (body as AnyObject) { return }
        motionManager.deviceMotionBody = body
    }

    func setNorthReference(_ reference: CompassNorthReference) {
        guard reference != northReference else { return }
        northReference = reference
        updateHeading()
    }

    private func updateHeading() {
        let authorized = manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse
        guard let reading = headingSample?.reading(reference: northReference,
            hasLocation: authorized && location != nil && CLLocationManager.locationServicesEnabled(),
            now: .now, requestedAt: startedAt) else {
            heading = nil
            headingState = CLLocationManager.headingAvailable() ? .unavailable : .unsupported
            return
        }
        rotation = reading.rotation(after: heading == nil ? nil : rotation)
        heading = reading
        headingState = .ready
    }

    private func startTiltUpdates() {
        guard motionRequestID == nil else { return }
        guard motionManager.isDeviceMotionAvailable else { tilt = nil; tiltState = .unsupported; return }
        let id = UUID(), requestedAt = ProcessInfo.processInfo.systemUptime
        motionRequestID = id
        lastMotionUptime = requestedAt
        tiltState = .waiting
        motionManager.deviceMotionUpdateInterval = 0.1
        // The default relative attitude reference does not require a valid compass or location.
        motionManager.startDeviceMotionUpdates(to: .main) { [weak self] data, error in
            let reading = data.flatMap {
                CompassTiltReading(gravityX: $0.gravity.x, gravityY: $0.gravity.y, gravityZ: $0.gravity.z,
                    sensorTimestamp: $0.timestamp, nowUptime: ProcessInfo.processInfo.systemUptime,
                    requestedAtUptime: requestedAt)
            }
            let hasError = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.active, self.motionRequestID == id else { return }
                if hasError {
                    self.stopTiltUpdates(); self.tilt = nil; self.tiltState = .unavailable; return
                }
                guard let reading else { return }
                self.lastMotionUptime = ProcessInfo.processInfo.systemUptime
                if self.tilt != reading { self.tilt = reading }
                if self.tiltState != .ready { self.tiltState = .ready }
            }
        }
        motionTimeout = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(5)) } catch { return }
                guard let self, self.active, self.motionRequestID == id else { return }
                if ProcessInfo.processInfo.systemUptime - self.lastMotionUptime >= 5 {
                    self.stopTiltUpdates(); self.tilt = nil; self.tiltState = .unavailable; return
                }
            }
        }
    }

    private func stopTiltUpdates() {
        motionRequestID = nil
        motionTimeout?.cancel()
        motionTimeout = nil
        motionManager.stopDeviceMotionUpdates()
    }

    func startPressureUpdates() {
        guard active, pressureRequestID == nil else { return }
        guard CMAltimeter.isRelativeAltitudeAvailable() else {
            pressure = nil; pressureState = .unsupported; return
        }
        switch CMAltimeter.authorizationStatus() {
        case .denied: pressure = nil; pressureState = .denied; return
        case .restricted: pressure = nil; pressureState = .restricted; return
        case .notDetermined, .authorized: break
        @unknown default: pressure = nil; pressureState = .failed; return
        }
        let id = UUID()
        let requestedAt = ProcessInfo.processInfo.systemUptime
        pressureRequestID = id
        pressureState = .waiting
        schedulePressureTimeout(id: id)
        altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, error in
            let kilopascals = data?.pressure.doubleValue
            let sensorTimestamp = data?.timestamp
            let hasError = error != nil
            Task { @MainActor [weak self] in
                guard let self, self.active, self.pressureRequestID == id else { return }
                switch CMAltimeter.authorizationStatus() {
                case .denied:
                    self.stopPressureUpdates(); self.pressure = nil; self.pressureState = .denied; return
                case .restricted:
                    self.stopPressureUpdates(); self.pressure = nil; self.pressureState = .restricted; return
                default: break
                }
                if hasError {
                    self.stopPressureUpdates(); self.pressureState = .failed; return
                }
                guard let kilopascals, let sensorTimestamp,
                      let reading = CompassPressureReading(kilopascals: kilopascals,
                        sensorTimestamp: sensorTimestamp, nowUptime: ProcessInfo.processInfo.systemUptime,
                        requestedAtUptime: requestedAt, timestamp: .now) else { return }
                self.schedulePressureTimeout(id: id)
                self.pressure = reading
                self.pressureState = .ready
            }
        }
    }

    private func schedulePressureTimeout(id: UUID) {
        pressureTimeout?.cancel()
        pressureTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, self.active, self.pressureRequestID == id else { return }
            self.stopPressureUpdates()
            self.pressureState = .failed
        }
    }

    private func stopPressureUpdates() {
        pressureRequestID = nil
        pressureTimeout?.cancel()
        pressureTimeout = nil
        altimeter.stopRelativeAltitudeUpdates()
    }

    func refresh() {
        guard active, locationState != .locating else { return }
        stopLocation()
        locationState = .locating
        forcePlaceLookup = true
        synchronizeAuthorization()
    }

    private func stopLocation() {
        manager.stopUpdatingLocation()
        updatingLocation = false
        locationTimeout?.cancel()
    }

    private func synchronizeAuthorization() {
        guard active else { return }
        let nextApproximate = manager.accuracyAuthorization == .reducedAccuracy
        if approximate != nextApproximate { stopLocation(); clearLocation() }
        approximate = nextApproximate
        switch manager.authorizationStatus {
        case .notDetermined: stopLocation(); clearLocation(); locationState = .needsPermission
        case .denied:
            stopLocation(); clearLocation()
            locationState = CLLocationManager.locationServicesEnabled() ? .denied : .servicesDisabled
        case .restricted: stopLocation(); clearLocation(); locationState = .restricted
        case .authorizedAlways, .authorizedWhenInUse:
            guard CLLocationManager.locationServicesEnabled() else {
                stopLocation(); clearLocation(); locationState = .servicesDisabled; return
            }
            guard !updatingLocation else { return }
            requestedAt = .now
            locationState = .locating
            updatingLocation = true
            manager.startUpdatingLocation()
            locationTimeout?.cancel()
            locationTimeout = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(20)) } catch { return }
                guard let self, self.active, self.locationState == .locating else { return }
                self.stopLocation()
                self.locationState = .failed("暂未获得有效位置，请到信号较好的位置重试。")
            }
        @unknown default: stopLocation(); clearLocation(); locationState = .failed("当前定位授权状态不可用。")
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        synchronizeAuthorization()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        guard active else { return }
        let age = Date.now.timeIntervalSince(newHeading.timestamp)
        guard age.isFinite, age >= -5, age <= 10, newHeading.timestamp >= startedAt.addingTimeInterval(-1) else { return }
        guard headingSample == nil || newHeading.timestamp >= headingSample!.timestamp else { return }
        headingTimeout?.cancel()
        headingSample = CompassHeadingSample(magneticDegrees: newHeading.magneticHeading,
            trueDegrees: newHeading.trueHeading, accuracy: newHeading.headingAccuracy, timestamp: newHeading.timestamp)
        updateHeading()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard active, updatingLocation else { return }
        // Permission can change between a callback being scheduled and delivered.
        guard manager.authorizationStatus == .authorizedAlways || manager.authorizationStatus == .authorizedWhenInUse else {
            synchronizeAuthorization(); return
        }
        let reduced = manager.accuracyAuthorization == .reducedAccuracy
        let readings = locations.compactMap { value in
            CompassLocationReading(coordinate: CompassCoordinate(latitude: value.coordinate.latitude, longitude: value.coordinate.longitude),
                horizontalAccuracy: value.horizontalAccuracy, altitude: value.altitude, verticalAccuracy: value.verticalAccuracy,
                timestamp: value.timestamp, approximate: reduced, requestedAt: requestedAt)
        }
        guard let latest = readings.max(by: { $0.timestamp < $1.timestamp }),
              location == nil || latest.timestamp >= location!.timestamp else { return }
        approximate = reduced
        locationTimeout?.cancel()
        location = latest
        locationState = .ready
        if northReference == .trueNorth, let sample = headingSample,
           sample.timestamp >= startedAt.addingTimeInterval(-1) { updateHeading() }
        lookupPlace(for: latest)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        guard active else { return }
        if let error = error as? CLError {
            if error.code == .headingFailure { headingSample = nil; heading = nil; headingState = .unavailable; return }
            if error.code == .locationUnknown { return }
            if error.code == .denied { stopLocation(); clearLocation(); synchronizeAuthorization(); return }
        }
        stopLocation()
        locationState = .failed("无法获取当前位置：" + error.localizedDescription)
    }

    private func clearLocation() {
        location = nil
        if northReference == .trueNorth { updateHeading() }
        cancelPlaceLookup()
        place = nil
        placeLookupFailed = false
        lastPlaceAttempt = nil
        lastPlaceSuccess = nil
        lastPlaceLocation = nil
        forcePlaceLookup = false
    }

    private func cancelPlaceLookup() {
        if placeRequestID != nil { lastPlaceAttempt = nil }
        placeRequestID = nil
        placeTask?.cancel()
        placeTimeout?.cancel()
        placeRequest?.cancel()
        placeTask = nil
        placeTimeout = nil
        placeRequest = nil
    }

    private func lookupPlace(for reading: CompassLocationReading) {
        let fix = CLLocation(latitude: reading.coordinate.latitude, longitude: reading.coordinate.longitude)
        if let place {
            let anchor = CLLocation(latitude: place.coordinate.latitude, longitude: place.coordinate.longitude)
            if !CompassPlaceLookupPolicy.mayUseResult(distance: anchor.distance(from: fix),
                requestedApproximate: place.approximate, currentApproximate: reading.approximate) {
                self.place = nil
                placeLookupFailed = false
            }
        }
        if let request = placeRequest, request.location.distance(from: fix) > 1_000 { cancelPlaceLookup() }
        guard placeTask == nil, CompassPlaceLookupPolicy.shouldRequest(lastAttempt: lastPlaceAttempt,
            lastSuccess: lastPlaceSuccess, distance: lastPlaceLocation?.distance(from: fix) ?? 0,
            force: forcePlaceLookup, now: .now) else { return }
        guard let request = MKReverseGeocodingRequest(location: fix) else { markPlaceLookupFailure(); return }
        request.preferredLocale = .current
        let id = UUID()
        placeRequestID = id
        placeRequest = request
        lastPlaceAttempt = .now
        lastPlaceLocation = fix
        forcePlaceLookup = false
        placeTimeout = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(20)) } catch { return }
            guard let self, self.active, self.placeRequestID == id else { return }
            self.placeRequestID = nil
            self.placeRequest?.cancel()
            self.placeTask?.cancel()
            self.placeTask = nil
            self.placeRequest = nil
            self.placeTimeout = nil
            self.markPlaceLookupFailure()
        }
        placeTask = Task { [weak self] in
            do {
                let items = try await request.mapItems
                guard let self, self.active, !Task.isCancelled, self.placeRequestID == id else { return }
                defer { self.finishPlaceLookup(id: id) }
                guard self.manager.authorizationStatus == .authorizedAlways || self.manager.authorizationStatus == .authorizedWhenInUse,
                      (self.manager.accuracyAuthorization == .reducedAccuracy) == reading.approximate else {
                    self.synchronizeAuthorization(); return
                }
                guard let current = self.location,
                      CompassPlaceLookupPolicy.mayUseResult(
                        distance: CLLocation(latitude: current.coordinate.latitude, longitude: current.coordinate.longitude).distance(from: fix),
                        requestedApproximate: reading.approximate, currentApproximate: current.approximate),
                      let item = items.first else { self.markPlaceLookupFailure(); return }
                // Display representations omit structured district/province fields; these remain on the map item's placemark.
                let address = item.placemark
                guard let name = CompassPlaceName(city: item.addressRepresentations?.cityName ?? address.locality,
                    district: address.subLocality ?? address.subAdministrativeArea,
                    region: address.administrativeArea, country: address.country, approximate: reading.approximate) else {
                    self.markPlaceLookupFailure(); return
                }
                self.place = CompassPlaceReading(name: name, coordinate: reading.coordinate, approximate: reading.approximate)
                self.lastPlaceSuccess = .now
                self.placeLookupFailed = false
            } catch {
                guard let self, self.active, !Task.isCancelled, self.placeRequestID == id else { return }
                self.markPlaceLookupFailure()
                self.finishPlaceLookup(id: id)
            }
        }
    }

    private func markPlaceLookupFailure() {
        placeLookupFailed = true
        lastPlaceSuccess = nil
    }

    private func finishPlaceLookup(id: UUID) {
        guard placeRequestID == id else { return }
        placeTimeout?.cancel()
        placeTimeout = nil
        placeTask = nil
        placeRequest = nil
        placeRequestID = nil
    }
}
