import DashCore
import SwiftUI

struct TripsView: View {
    @Bindable var model: DashModel
    private static let sources: [Readout] = [.speed, .rpm, .maf, .fuel]
    @State private var isFilling = false
    @State private var gallons = ""
    @State private var result: String?

    var body: some View {
        NavigationStack {
            List {
                Section("This drive") { TripRows(trip: model.trips.drive) }
                Section {
                    Toggle("Record in the background", isOn: $model.isRecording)
                } footer: {
                    Text("Off: only what's on a screen is read, so trips count only while this screen or speed, rpm and airflow are showing, and warnings only watch what's showing. On: everything is counted and watched, and the gauges pause briefly every 4 seconds.")
                }
                Section {
                    TripRows(trip: model.trips.tank)
                    Button("I filled up", systemImage: "fuelpump") { isFilling = true }
                } header: {
                    Text("Since fill-up")
                } footer: {
                    Text(result ?? "Enter the gallons at each fill-up to make the fuel numbers more accurate.")
                }
                Section("Trip A") {
                    TripRows(trip: model.trips.tripA)
                    Button("Reset trip A", role: .destructive) { model.resetTripA() }
                }
                Section("Earlier drives") {
                    if model.trips.history.isEmpty { Text("None yet").foregroundStyle(.secondary) }
                    ForEach(Array(model.trips.history.enumerated()), id: \.offset) { _, trip in
                        LabeledContent {
                            Text(trip.mpg.map { "\($0.formatted(.number.precision(.fractionLength(1)))) mpg" } ?? "–")
                        } label: {
                            Text(trip.start?.formatted(date: .abbreviated, time: .shortened) ?? "")
                            Text("\(trip.miles.formatted(.number.precision(.fractionLength(1)))) mi")
                        }
                    }
                }
            }
            .navigationTitle("Trips")
            .onAppear { model.show(Self.sources) }
            .onDisappear { model.hide(Self.sources) }
            .alert("Gallons pumped", isPresented: $isFilling) {
                TextField("Gallons", text: $gallons).keyboardType(.decimalPad)
                Button("Save") {
                    if let amount = try? Double(gallons, format: .number), amount > 0 { result = model.filledUp(gallons: amount) }
                    gallons = ""
                }
                Button("Cancel", role: .cancel) { gallons = "" }
            }
        }
    }
}

private struct TripRows: View {
    let trip: TripTotals

    var body: some View {
        ForEach(trip.rows, id: \.self) { LabeledContent($0[0], value: $0[1]) }
    }
}
