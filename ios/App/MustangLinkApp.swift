import AppIntents
import SwiftUI

@main
struct MustangLinkApp: App {
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            MainView(model: .shared)
                .preferredColorScheme(.dark)
                .tint(.orange)
                .task { if ProcessInfo.processInfo.arguments.contains("--start") { await DashModel.shared.start() } }
        }
        .onChange(of: phase) {
            // iOS ends a Live Activity after 8 hours, or the driver may have swiped it away.
            if phase == .active { DashModel.shared.ensureActivity() }
            DashModel.shared.isInFront = phase == .active
        }
    }
}

/// For a Shortcuts automation: "When CarPlay connects, Start Gauges". This kind of intent may start a Live Activity
/// without opening the app.
struct StartGauges: LiveActivityIntent {
    static let title: LocalizedStringResource = "Start Gauges"
    static let description: IntentDescription? = IntentDescription("Connects to the OBD adapter and shows the gauges in CarPlay.")

    @MainActor func perform() async throws -> some IntentResult {
        await DashModel.shared.start()
        // Gives the connection time to come up while iOS still keeps the app awake for this intent.
        try? await Task.sleep(for: .seconds(15))
        return .result()
    }
}

struct MainView: View {
    enum Screen: String { case drive, sensors, trips, runs, car }

    let model: DashModel
    /// Launching with `-screen car` opens that one, for the screenshots.
    @State private var screen = UserDefaults.standard.string(forKey: "screen").flatMap(Screen.init) ?? .drive

    var body: some View {
        TabView(selection: $screen) {
            Tab("Drive", systemImage: "gauge.with.needle", value: .drive) { DriveView(model: model) }
            Tab("Sensors", systemImage: "waveform.path.ecg", value: .sensors) { SensorsView(model: model) }
            Tab("Trips", systemImage: "road.lanes", value: .trips) { TripsView(model: model) }
            Tab("Runs", systemImage: "stopwatch", value: .runs) { RunsView(model: model) }
            Tab("Car", systemImage: "car", value: .car) { CarView(model: model) }
        }
    }
}
