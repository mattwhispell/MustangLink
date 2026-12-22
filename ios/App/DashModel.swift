import ActivityKit
import CoreLocation
import DashCore
import Observation

/// Ties the adapter, the gauges and the Live Activity (the CarPlay tile) together.
@MainActor @Observable
final class DashModel {
    static let shared = DashModel()

    /// How often the tile may change. The adapter delivers each value about once a second.
    private static let tileInterval: Duration = .seconds(1)
    /// The tile says "paused" if the app hasn't renewed it for this long.
    private static let staleAfter: TimeInterval = 15
    /// Stop when the car has been silent this long, so the phone isn't kept busy after a drive.
    private static let idleLimit: TimeInterval = 10 * 60

    private(set) var isRunning = false
    private(set) var status = "Stopped"
    private(set) var journal: [String] = []
    private var values: [Readout: (value: Double, at: Date)] = [:]
    /// The four gauges on the CarPlay tile.
    var slots: [Readout] {
        didSet { UserDefaults.standard.set(slots.map(\.rawValue), forKey: "slots") }
    }

    @ObservationIgnored private let link = AdapterLink()
    @ObservationIgnored private let location = CLLocationManager()
    @ObservationIgnored private let locationDelegate = LocationDelegate()
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var sessionTask: Task<Void, Never>?
    @ObservationIgnored private var ticker: Task<Void, Never>?
    @ObservationIgnored private var activity: Activity<DashAttributes>?
    @ObservationIgnored private var shown: (state: DashAttributes.ContentState, at: Date)?
    @ObservationIgnored private var lastData = Date.now

    private init() {
        let saved = (UserDefaults.standard.stringArray(forKey: "slots") ?? []).compactMap(Readout.init(rawValue:))
        slots = saved.count == 4 ? saved : [.rpm, .coolant, .trans, .volts]
        location.delegate = locationDelegate
        link.log = { text in MainActor.assumeIsolated { DashModel.shared.note(text) } }
        link.onReady = { MainActor.assumeIsolated { DashModel.shared.startSession() } }
        link.onBytes = { bytes in MainActor.assumeIsolated { DashModel.shared.session?.received(bytes) } }
        link.onLost = { MainActor.assumeIsolated { DashModel.shared.endSession() } }
    }

    // MARK: Values

    /// The value as text, or "–" if there is none or it's too old to trust.
    func text(_ readout: Readout, now: Date = .now) -> String {
        guard let v = values[readout], now.timeIntervalSince(v.at) <= readout.maxAge else { return "–" }
        return readout.text(v.value)
    }

    var tile: DashAttributes.ContentState {
        let now = Date.now
        let hasData = isRunning && now.timeIntervalSince(lastData) < 30 && !values.isEmpty
        return .init(message: hasData ? nil : status, cells: slots.map {
            .init(name: $0.name, value: text($0, now: now), unit: $0.unit)
        })
    }

    private func store(_ readout: Readout, _ value: Double) {
        note("Live")
        values[readout] = (value, .now)
        lastData = .now
    }

    // MARK: Start and stop

    func start() async {
        guard !isRunning else { return ensureActivity() }
        isRunning = true
        lastData = .now
        note("Starting")
        for old in Activity<DashAttributes>.activities { await old.end(nil, dismissalPolicy: .immediate) }
        ensureActivity()

        #if targetEnvironment(simulator)
        startDemo()
        #else
        // Location updates are what reliably lets iOS keep the app, and its Live Activity, running behind CarPlay.
        location.requestAlwaysAuthorization()
        location.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        location.pausesLocationUpdatesAutomatically = false
        location.allowsBackgroundLocationUpdates = true
        location.startUpdatingLocation()
        link.open()
        #endif

        ticker = Task {
            while !Task.isCancelled {
                await updateActivity()
                if Date.now.timeIntervalSince(lastData) > Self.idleLimit {
                    note("No data from the car for 10 minutes")
                    await stop()
                }
                try? await Task.sleep(for: Self.tileInterval)
            }
        }
    }

    func stop() async {
        guard isRunning else { return }
        isRunning = false
        ticker?.cancel()
        link.close()
        endSession()
        location.stopUpdatingLocation()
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
                let session = Session(write: link.send) { [weak self] in self?.store($0, $1) }
                self.session = session
                do { try await session.run() } catch {
                    if Task.isCancelled { return }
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
        values = [:]
    }

    /// Repeats of the same line (the retries while parked) aren't logged again.
    private func note(_ text: String) {
        guard text != status else { return }
        status = text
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
            note("CarPlay tile couldn't start: \(error.localizedDescription)")
        }
    }

    private func content(_ state: DashAttributes.ContentState) -> ActivityContent<DashAttributes.ContentState> {
        shown = (state, .now)
        return ActivityContent(state: state, staleDate: Date.now + Self.staleAfter)
    }

    private func updateActivity() async {
        let state = tile
        // Renew an unchanged tile now and then, so it doesn't go stale.
        if let shown, shown.state == state, Date.now.timeIntervalSince(shown.at) < Self.staleAfter / 3 { return }
        await activity?.update(content(state))
    }

    #if targetEnvironment(simulator)
    private func startDemo() {
        Task {
            var t = 0.0
            while isRunning {
                t += 0.5
                store(.rpm, 2100 + 900 * sin(t))
                store(.speed, 45 + 10 * sin(t / 3))
                let steady: [Readout: Double] = [.coolant: 196, .trans: 178, .volts: 14.3, .fuel: 62, .load: 38, .throttle: 17, .intake: 71, .outside: 34]
                for (readout, value) in steady { store(readout, value) }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }
    #endif
}

/// Core Location wants a delegate, but the positions themselves aren't used.
private final class LocationDelegate: NSObject, CLLocationManagerDelegate {
    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {}
    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}
}
