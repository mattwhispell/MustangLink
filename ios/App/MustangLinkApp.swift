import AppIntents
import DashCore
import SwiftUI

@main
struct MustangLinkApp: App {
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            DashView(model: .shared)
                .preferredColorScheme(.dark)
                .task { if ProcessInfo.processInfo.arguments.contains("--start") { await DashModel.shared.start() } }
        }
        .onChange(of: phase) {
            // iOS ends a Live Activity after 8 hours, or the driver may have swiped it away.
            if phase == .active { DashModel.shared.ensureActivity() }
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

struct DashView: View {
    @Bindable var model: DashModel

    var body: some View {
        NavigationStack {
            List {
                Section {
                    // Redrawn every second so old values disappear even when nothing new arrives.
                    TimelineView(.periodic(from: .now, by: 1)) { _ in
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 95))], spacing: 16) {
                            ForEach(Readout.allCases) { r in
                                DashCell(cell: .init(name: r.name, value: model.text(r), unit: r.unit))
                            }
                        }
                    }
                } header: {
                    Text(model.status)
                }
                Section {
                    Button(model.isRunning ? "Stop" : "Start", systemImage: model.isRunning ? "stop.fill" : "play.fill") {
                        Task { if model.isRunning { await model.stop() } else { await model.start() } }
                    }
                }
                Section("CarPlay tile") {
                    ForEach(model.slots.indices, id: \.self) { i in
                        Picker("Gauge \(i + 1)", selection: $model.slots[i]) {
                            ForEach(Readout.allCases) { Text($0.name).tag($0) }
                        }
                    }
                }
                Section("Log") {
                    ShareLink("Share log", item: model.journal.joined(separator: "\n"))
                    ForEach(Array(model.journal.suffix(30).reversed().enumerated()), id: \.offset) {
                        Text($0.element).font(.caption.monospaced())
                    }
                }
            }
            .navigationTitle("Mustang Link")
        }
    }
}
