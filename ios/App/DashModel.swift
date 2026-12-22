import ActivityKit
import CoreLocation
import CoreMotion
import DashCore
import Observation

/// Something worth remembering, and when it was true.
struct Dated<Value: Codable>: Codable {
    var value: Value
    var at: Date
}

/// Ties the adapter, the head unit, the screens and the Live Activity (the CarPlay tile) together.
@MainActor @Observable
final class DashModel {
    static let shared = DashModel()

    /// The tile says "paused" if the app hasn't renewed it for this long.
    private static let staleAfter: TimeInterval = 15
    /// Stop when the car has been silent this long, so the phone isn't kept busy after a drive.
    private static let idleLimit: TimeInterval = 10 * 60

    private(set) var isRunning = false
    private(set) var status = "Stopped"
    private(set) var journal: [String] = []
    private var values: [Readout: (value: Double, at: Date)] = [:]

    // Kept between starts, with the time they were last seen
    private(set) var tires: [Wheel: TireReading] { didSet { save(tires, "tires") } }
    private(set) var climate: Dated<ClimateState>? { didSet { save(climate, "climate") } }
    private(set) var scan: Dated<[ModuleReport]>? { didSet { save(scan, "scan") } }
    private(set) var engine: Dated<EngineStatus>? { didSet { save(engine, "engine") } }
    private(set) var trips: TripBook

    private(set) var scanProgress: String?
    /// What the speed test found, one line per setting.
    private(set) var speedResults: [String] { didSet { save(speedResults, "speedResults") } }
    private(set) var isTestingSpeed = false
    private(set) var warnings: [Warning] = []
    private(set) var runs = RunTimer()
    private(set) var gMeter = GMeter()
    private(set) var headUnitConnected = false

    /// The four gauges on the CarPlay tile.
    var slots: [Readout] {
        didSet {
            save(slots, "slots")
            session?.favorites = slots
        }
    }

    /// The Runs screen is open: speed updates faster and the accelerometer is on.
    var isTiming = false {
        didSet {
            session?.focus = isTiming
            if isTiming { startMotion() } else { motion.stopDeviceMotionUpdates() }
        }
    }

    @ObservationIgnored private let link = AdapterLink()
    @ObservationIgnored private let headUnit = HeadUnitLink()
    @ObservationIgnored private let location = CLLocationManager()
    @ObservationIgnored private let locationDelegate = LocationDelegate()
    @ObservationIgnored private let motion = CMMotionManager()
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var sessionTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var activity: Activity<DashAttributes>?
    @ObservationIgnored private var shown: (state: DashAttributes.ContentState, at: Date)?
    @ObservationIgnored private var lastData = Date.now
    @ObservationIgnored private var lastTick = Date.now
    @ObservationIgnored private var tripsSavedAt = Date.now
    @ObservationIgnored private var gears = GearEstimator()
    @ObservationIgnored private var filter = WarningFilter()

    private init() {
        tires = Self.load("tires") ?? [:]
        climate = Self.load("climate")
        scan = Self.load("scan")
        engine = Self.load("engine")
        trips = Self.load("trips") ?? TripBook()
        speedResults = Self.load("speedResults") ?? []
        let saved: [Readout] = Self.load("slots") ?? []
        slots = saved.count == 4 ? saved : [.rpm, .coolant, .trans, .volts]
        runs.bestZeroTo60 = Self.load("best0-60")
        runs.bestFiveTo60 = Self.load("best5-60")

        location.delegate = locationDelegate
        link.log = { text in MainActor.assumeIsolated { DashModel.shared.note(text) } }
        link.onReady = { MainActor.assumeIsolated { DashModel.shared.startSession() } }
        link.onBytes = { bytes in MainActor.assumeIsolated { DashModel.shared.session?.received(bytes) } }
        link.onLost = { MainActor.assumeIsolated { DashModel.shared.endSession() } }
        headUnit.onMessage = { message in MainActor.assumeIsolated { DashModel.shared.received(message) } }
    }

    private static func load<Value: Decodable>(_ key: String) -> Value? {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode(Value.self, from: $0) }
    }

    private func save(_ value: some Encodable, _ key: String) {
        UserDefaults.standard.set(try? JSONEncoder().encode(value), forKey: key)
    }

    // MARK: Values

    /// The current value, or nil if there is none or it's too old to trust.
    func value(_ readout: Readout, within age: TimeInterval? = nil) -> Double? {
        guard let v = values[readout], Date.now.timeIntervalSince(v.at) <= age ?? readout.maxAge else { return nil }
        return v.value
    }

    func text(_ readout: Readout) -> String { value(readout).map(readout.text) ?? "–" }

    var isLive: Bool { isRunning && !values.isEmpty && Date.now.timeIntervalSince(lastData) < 40 }

    private var tile: DashAttributes.ContentState {
        .init(message: isLive ? nil : status, cells: slots.map { .init(name: $0.name, value: text($0), unit: $0.unit) })
    }

    private func handle(_ event: Session.Event) {
        let now = Date.now
        lastData = now
        switch event {
        case .value(let readout, let value):
            note("Live")
            values[readout] = (value, now)
            derive(from: readout, value, now)
        case .tire(let wheel, let psi): tires[wheel] = TireReading(psi: psi, at: now)
        case .engineStatus(let status): engine = Dated(value: status, at: now)
        case .scanProgress(let text): scanProgress = text
        case .scanned(let reports):
            scanProgress = nil
            scan = Dated(value: reports, at: now)
            log("Scanned \(reports.count) modules, \(reports.reduce(0) { $0 + $1.codes.count }) codes")
        case .speed(let interval, let rate):
            speedResults.append("\(interval) ms: \(rate.formatted(.number.precision(.fractionLength(1)))) values a second")
            log("Speed test, " + speedResults.last!)
        case .speedTested(let best):
            isTestingSpeed = false
            save(best, "interval")
            speedResults.append("Using \(best) ms")
            log("Speed test: using \(best) ms")
        }
    }

    func testSpeed() {
        guard let session else { return }
        speedResults = []
        isTestingSpeed = true
        session.requestSpeedTest()
    }

    private func derive(from readout: Readout, _ value: Double, _ now: Date) {
        switch readout {
        case .speed:
            runs.add(mph: value, at: now.timeIntervalSinceReferenceDate)
            if runs.bestZeroTo60 != Self.load("best0-60") { save(runs.bestZeroTo60, "best0-60") }
            if runs.bestFiveTo60 != Self.load("best5-60") { save(runs.bestFiveTo60, "best5-60") }
        case .maf:
            let power = value * 1.25   // a gasoline engine makes roughly this much per g/s of air
            values[.power] = (power, now)
            if let rpm = self.value(.rpm), rpm > 900 { values[.torque] = (power * 5252 / rpm, now) }
            if let mph = self.value(.speed), mph > 2 { values[.mpgNow] = (min(mph / max(trips.fuelRate(maf: value), 0.01), 99.9), now) }
        default: break
        }
        if readout == .speed || readout == .rpm, let rpm = self.value(.rpm), let mph = self.value(.speed) {
            values[.gear] = gears.update(rpm: rpm, mph: mph).map { (Double($0), now) }
        }
    }

    private func received(_ message: HeadUnitMessage) {
        guard let state = message.climate else { return }
        let at = Date.now - (message.age ?? 0)
        // The same report comes every 5 seconds; its age is only whole seconds.
        if climate?.value != state || abs(at.timeIntervalSince(climate!.at)) > 2 { climate = Dated(value: state, at: at) }
    }

    fileprivate func received(_ fix: CLLocation) {
        let now = Date.now
        if fix.speed >= 0 { values[.gpsSpeed] = (fix.speed * 2.236936, now) }
        if fix.verticalAccuracy > 0 { values[.altitude] = (fix.altitude * 3.28084, now) }
        if fix.course >= 0, fix.speed > 1 { values[.heading] = (fix.course, now) }
    }

    /// Once a second: trips, warnings and the CarPlay tile.
    private func tick() async {
        let now = Date.now
        let seconds = now.timeIntervalSince(lastTick)
        lastTick = now
        // The engine is running and the data isn't paused.
        if seconds < 5, let rpm = value(.rpm), let mph = value(.speed) {
            trips.add(at: now, seconds: seconds, mph: mph, maf: value(.maf, within: 5) ?? 0, rpm: rpm, fuel: value(.fuel))
            values[.mpgDrive] = trips.drive.mpg.map { ($0, now) }
            values[.range] = trips.range(fuel: value(.fuel)).map { ($0, now) }
            if now.timeIntervalSince(tripsSavedAt) > 30 { saveTrips() }
        }
        headUnitConnected = headUnit.isConnected

        // Not from a status saved on an earlier drive.
        let engineLight = engine.map { $0.value.lightOn && now.timeIntervalSince($0.at) < 16 * 60 } ?? false
        let found = Warnings.check(value: { value($0) }, tires: tires, engineLight: engineLight, now: now)
        let active = isLive ? filter.update(found, now: now) : []
        let new = active.filter { w in !warnings.contains { $0.id == w.id } }
        warnings = active
        new.forEach { log("Warning: \($0.title), \($0.detail)") }
        await updateActivity(alert: new.first)

        if now.timeIntervalSince(lastData) > Self.idleLimit {
            note("No data from the car for 10 minutes")
            await stop()
        }
    }

    private func saveTrips() {
        tripsSavedAt = .now
        save(trips, "trips")
    }

    // MARK: Buttons

    func readTires() { session?.requestService() }

    func scanCodes() {
        guard let session else { return }
        scanProgress = "Starting"
        session.requestScan()
    }

    func resetTripA() {
        trips.resetTripA()
        saveTrips()
    }

    func filledUp(gallons: Double) -> String {
        let result = trips.filledUp(gallons: gallons)
        saveTrips()
        log(result)
        return result
    }

    func clearRuns(andBests: Bool) {
        runs.clearTimes(andBests: andBests)
        gMeter.clearPeaks()
        if andBests {
            save(runs.bestZeroTo60, "best0-60")
            save(runs.bestFiveTo60, "best5-60")
        }
    }

    private func startMotion() {
        guard motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 0.05
        motion.startDeviceMotionUpdates(to: .main) { data, _ in
            guard let data else { return }
            MainActor.assumeIsolated {
                let model = DashModel.shared
                model.gMeter.add(user: SIMD3(data.userAcceleration.x, data.userAcceleration.y, data.userAcceleration.z),
                                 gravity: SIMD3(data.gravity.x, data.gravity.y, data.gravity.z),
                                 carAcceleration: model.runs.acceleration)
            }
        }
    }

    // MARK: Start and stop

    func start() async {
        guard !isRunning else { return ensureActivity() }
        isRunning = true
        lastData = .now
        lastTick = .now
        note("Starting")
        for old in Activity<DashAttributes>.activities { await old.end(nil, dismissalPolicy: .immediate) }
        ensureActivity()

        #if targetEnvironment(simulator)
        startDemo()
        #else
        // Location updates are also what reliably lets iOS keep the app, and its Live Activity, running behind CarPlay.
        location.requestAlwaysAuthorization()
        location.desiredAccuracy = kCLLocationAccuracyBest
        location.activityType = .automotiveNavigation
        location.pausesLocationUpdatesAutomatically = false
        location.allowsBackgroundLocationUpdates = true
        location.startUpdatingLocation()
        link.open()
        headUnit.open()
        #endif

        ticker = Task {
            while !Task.isCancelled {
                await tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    func stop() async {
        guard isRunning else { return }
        isRunning = false
        ticker?.cancel()
        link.close()
        headUnit.close()
        headUnitConnected = false
        endSession()
        location.stopUpdatingLocation()
        warnings = []
        saveTrips()
        note("Stopped")
        await activity?.end(nil, dismissalPolicy: .immediate)
        activity = nil
        shown = nil
    }

    private func startSession() {
        endSession()
        note("Connecting to the car")
        sessionTask = Task {
            while !Task.isCancelled {
                let session = Session(interval: Self.load("interval") ?? 50, write: link.send) { [weak self] in self?.handle($0) }
                session.favorites = slots
                session.focus = isTiming
                session.isBusy = { [weak self] in self?.runs.isRunning ?? false }
                self.session = session
                do { try await session.run() } catch {
                    if Task.isCancelled { return }
                    scanProgress = nil
                    isTestingSpeed = false
                    switch error as? Session.Failure {
                    case .wrongAdapter: note("This adapter doesn't answer like an HT500")
                    case .carNotAnswering: note("Waiting for the car (is the ignition on?)")
                    case .stalled: note("The car stopped sending data")
                    default: break
                    }
                }
                try? await Task.sleep(for: .seconds(5))
            }
        }
    }

    private func endSession() {
        sessionTask?.cancel()
        session?.close()
        session = nil
        scanProgress = nil
        isTestingSpeed = false
        values = [:]
    }

    /// Changes the status. Repeats of the same one (the retries while parked) aren't logged again.
    private func note(_ text: String) {
        guard text != status else { return }
        status = text
        log(text)
    }

    private func log(_ text: String) {
        journal.append("\(Date.now.formatted(date: .omitted, time: .standard))  \(text)")
        if journal.count > 200 { journal.removeFirst() }
    }

    // MARK: Live Activity

    /// Creates the Live Activity if there is none. iOS allows that only in the foreground or from the Shortcuts action.
    func ensureActivity() {
        guard isRunning, activity?.activityState != .active, activity?.activityState != .stale else { return }
        do {
            activity = try Activity.request(attributes: DashAttributes(), content: content(tile))
        } catch {
            log("CarPlay tile couldn't start: \(error.localizedDescription)")
        }
    }

    private func content(_ state: DashAttributes.ContentState) -> ActivityContent<DashAttributes.ContentState> {
        shown = (state, .now)
        return ActivityContent(state: state, staleDate: Date.now + Self.staleAfter)
    }

    /// `alert` pops up in CarPlay even when the Dashboard isn't open.
    private func updateActivity(alert: Warning?) async {
        let state = tile
        // Renew an unchanged tile now and then, so it doesn't go stale.
        if alert == nil, let shown, shown.state == state, Date.now.timeIntervalSince(shown.at) < Self.staleAfter / 3 { return }
        let popUp = alert.map { AlertConfiguration(title: "\($0.title)", body: "\($0.detail)", sound: .default) }
        await activity?.update(content(state), alertConfiguration: popUp)
    }

    #if targetEnvironment(simulator)
    private func startDemo() {
        func report(_ module: Module, _ code: [UInt8]) -> ModuleReport {
            var bytes = [UInt8](repeating: 0, count: 40)
            bytes[4] = 0xAA
            bytes[7] = module.rawValue
            bytes.replaceSubrange(19..<(19 + code.count), with: code)
            return ModuleReport(bytes)!
        }
        handle(.engineStatus(EngineStatus([0x81, 0x07, 0xE5, 0x04])!))
        handle(.scanned([report(.engine, [0x04, 0x56, 0, 0x09, 0x11]), report(.steering, [0xF0, 0x03, 0x16, 0x08, 0x11]), report(.brakes, [])]))
        for (wheel, psi) in zip(Wheel.allCases, [35.75, 38.25, 34.75, 25.5]) { handle(.tire(wheel, psi: psi)) }
        let line = #"{"climate":{"ac":true,"recirculation":false,"fan":7,"setF":409.0,"frontDefrost":true,"rearDefrost":true},"age":95}"#
        received(HeadUnitMessage(line: Data(line.utf8))!)
        Task {
            var t = 0.0
            while isRunning {
                t += 0.5
                for readout in Readout.allCases where readout.pid != nil {
                    let value: Double = switch readout {
                    case .rpm: 2100 + 300 * sin(t)
                    case .speed: 45 + 5 * sin(t / 3)
                    case .coolant: 196
                    case .volts: 14.3
                    case .fuel: 62
                    case .maf: 18
                    case .outside: 34
                    case .fuelSystem: 2
                    case .lambda1, .lambda2, .lambdaTarget: 0.998
                    case .catalyst1, .catalyst2: 1120
                    case .barometer: 29.8
                    default: 17
                    }
                    handle(.value(readout, value))
                }
                handle(.value(.trans, 178))
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
    #endif
}

private final class LocationDelegate: NSObject, CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let last = locations.last else { return }
        MainActor.assumeIsolated { DashModel.shared.received(last) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
