import DashCore
import SwiftUI

struct DriveView: View {
    @Bindable var model: DashModel

    var body: some View {
        NavigationStack {
            List {
                ForEach(model.warnings) { WarningRow(warning: $0) }
                Section(model.status) {
                    ReadoutGrid(model: model, readouts: [.speed, .rpm, .gear, .coolant, .trans, .volts, .fuel, .range, .mpgNow, .outside, .power, .heading])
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
                NavigationLink("Log") { LogView(lines: model.journal) }
            }
            .navigationTitle("Mustang Link")
        }
    }
}

struct WarningRow: View {
    let warning: Warning

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(warning.title).bold()
                Text(warning.detail).font(.subheadline)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.red)
        }
    }
}

struct ReadoutGrid: View {
    let model: DashModel
    let readouts: [Readout]

    var body: some View {
        // Redrawn every second so old values disappear even when nothing new arrives.
        TimelineView(.periodic(from: .now, by: 1)) { _ in
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 95))], spacing: 16) {
                ForEach(readouts) { r in
                    DashCell(cell: .init(name: r.name, value: model.text(r), unit: r.unit))
                        // Dimmed until it has been read again since the screen was opened.
                        .opacity(model.value(r, within: 90) == nil ? 0.5 : 1)
                }
            }
        }
        // Only the sections on screen are read from the car.
        .onAppear { model.show(readouts) }
        .onDisappear { model.hide(readouts) }
    }
}

struct SensorsView: View {
    let model: DashModel

    var body: some View {
        NavigationStack {
            List {
                ForEach(Readout.Group.allCases, id: \.self) { group in
                    Section(group.rawValue) { ReadoutGrid(model: model, readouts: Readout.allCases.filter { $0.group == group }) }
                }
                Section {
                    ForEach(model.speedResults, id: \.self) { Text($0).monospacedDigit() }
                    if model.isTestingSpeed {
                        HStack { ProgressView(); Text("Testing, about 25 seconds") }
                    } else {
                        Button("Find the fastest speed", systemImage: "speedometer") { model.testSpeed() }.disabled(!model.isLive)
                    }
                } header: {
                    Text("Adapter speed")
                } footer: {
                    Text("Only what's on screen is read, and fast-changing values most often. The app found the fastest way to read by itself on the first drive; the test repeats that with the engine running. It counts two sensors, rpm and speed.")
                }
            }
            .navigationTitle("Sensors")
        }
    }
}

struct LogView: View {
    let lines: [String]

    var body: some View {
        List(Array(lines.reversed().enumerated()), id: \.offset) { Text($0.element).font(.caption.monospaced()) }
            .navigationTitle("Log")
            .toolbar { ShareLink(item: lines.joined(separator: "\n")) }
    }
}
