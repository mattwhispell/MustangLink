import DashCore
import SwiftUI

struct RunsView: View {
    @Bindable var model: DashModel

    var body: some View {
        NavigationStack {
            List {
                Section(model.runs.status) {
                    time("0-30 mph", model.runs.zeroTo30)
                    time("0-60 mph", model.runs.zeroTo60, best: model.runs.bestZeroTo60)
                    time("5-60 mph, rolling", model.runs.fiveTo60, best: model.runs.bestFiveTo60)
                    time("60-0 mph", model.runs.sixtyToZero)
                    LabeledContent("Quarter mile") {
                        Text(seconds(model.runs.quarterMile) + (model.runs.quarterMileMph.map { " at \(Int($0)) mph" } ?? ""))
                    }
                }
                Section {
                    if model.gMeter.isReady {
                        GDot(forward: model.gMeter.forward, sideways: model.gMeter.sideways).frame(height: 180)
                    } else {
                        Text("Mount the phone, then speed up and slow down a few times so it learns which way is forward.")
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("Peak speeding up", value: g(model.gMeter.peakForward))
                    LabeledContent("Peak braking", value: g(model.gMeter.peakBraking))
                    LabeledContent("Peak cornering", value: g(model.gMeter.peakSideways))
                } header: {
                    Text("G-meter")
                }
                Section { ReadoutGrid(model: model, readouts: [.speed, .rpm, .gear, .power, .torque, .throttle]) }
                Section {
                    Button("Clear times and peaks") { model.clearRuns(andBests: false) }
                    Button("Clear best times too", role: .destructive) { model.clearRuns(andBests: true) }
                } footer: {
                    Text("Only for a closed course. While this screen is open, speed updates about twice as often and the other sensors less.")
                }
            }
            .navigationTitle("Runs")
            .onAppear { model.isTiming = true }
            .onDisappear { model.isTiming = false }
        }
    }

    private func seconds(_ value: Double?) -> String { value.map { $0.formatted(.number.precision(.fractionLength(2))) + " s" } ?? "–" }
    private func g(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) + " g" }

    private func time(_ name: String, _ value: Double?, best: Double? = nil) -> some View {
        LabeledContent {
            Text(seconds(value))
        } label: {
            Text(name)
            if let best { Text("Best \(seconds(best))") }
        }
    }
}

/// A dot in rings of 0.5 g.
private struct GDot: View {
    let forward: Double
    let sideways: Double

    var body: some View {
        GeometryReader { space in
            let radius = min(space.size.width, space.size.height) / 2
            ZStack {
                Circle().stroke(.secondary)
                Circle().stroke(.secondary).padding(radius / 2)
                Circle().fill(.orange).frame(width: 18, height: 18)
                    .offset(x: max(-1, min(1, sideways)) * radius, y: -max(-1, min(1, forward)) * radius)
            }
            .frame(width: space.size.width, height: space.size.height)
        }
        .accessibilityElement()
        .accessibilityLabel("Forward \(forward.formatted(.number.precision(.fractionLength(1)))) g, sideways \(sideways.formatted(.number.precision(.fractionLength(1)))) g")
    }
}
