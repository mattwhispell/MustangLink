import DashCore
import SwiftUI

struct TripsView: View {
    let model: DashModel
    @State private var isFilling = false
    @State private var gallons = ""
    @State private var result: String?

    var body: some View {
        NavigationStack {
            List {
                Section("This drive") { TripRows(trip: model.trips.drive) }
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
        LabeledContent("Distance", value: number(trip.miles, 1, "mi"))
        LabeledContent("Economy", value: number(trip.mpg, 1, "mpg"))
        LabeledContent("Fuel used", value: number(trip.gallons, 2, "gal"))
        LabeledContent("Moving", value: Duration.seconds(trip.movingSeconds).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated)))
        LabeledContent("Average, top speed", value: number(trip.averageMph, 0, "") + " / " + number(trip.maxMph, 0, "mph"))
        LabeledContent("Highest rpm", value: number(trip.maxRpm, 0, ""))
    }

    private func number(_ value: Double?, _ digits: Int, _ unit: String) -> String {
        value.map { ($0.formatted(.number.precision(.fractionLength(digits)).grouping(.never)) + " " + unit).trimmingCharacters(in: .whitespaces) } ?? "–"
    }
}
