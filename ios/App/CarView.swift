import DashCore
import SwiftUI

/// Climate, tires and trouble codes: always the last known state, with its time.
struct CarView: View {
    let model: DashModel

    var body: some View {
        NavigationStack {
            List {
                climate
                tires
                codes
            }
            .navigationTitle("Car")
            .onAppear { model.showCar(true) }
            .onDisappear { model.showCar(false) }
        }
    }

    private func seen(_ date: Date) -> String {
        "\(date.formatted(.dateTime.month().day().hour().minute())), \(date.formatted(.relative(presentation: .named)))"
    }

    private var climate: some View {
        Section {
            if let c = model.climate?.value {
                LabeledContent("Temperature", value: c.temperature)
                LabeledContent("Fan", value: c.fan == 0 ? "Off" : "\(c.fan) of 7")
                state("Front defrost", c.frontDefrost)
                state("Rear defrost", c.rearDefrost)
                state("A/C", c.ac)
                state("Recirculation", c.recirculation)
            } else {
                Text("Nothing from the head unit yet").foregroundStyle(.secondary)
            }
        } header: {
            Text("Climate")
        } footer: {
            VStack(alignment: .leading) {
                if let at = model.climate?.at { Text("Last change reported \(seen(at))") }
                Text(model.headUnitConnected ? "Connected to Winter Mode on the head unit."
                     : "Not connected to the head unit. It needs Winter Mode running there and wireless CarPlay.")
            }
        }
    }

    private func state(_ name: String, _ isOn: Bool) -> some View {
        LabeledContent(name) { Text(isOn ? "On" : "Off").foregroundStyle(isOn ? .orange : .secondary) }
    }

    private var tires: some View {
        Section {
            ForEach(Wheel.allCases) { wheel in
                LabeledContent {
                    Text(model.tires[wheel].map { "\($0.psi.formatted(.number.precision(.fractionLength(1)))) psi" } ?? "–")
                } label: {
                    Text(wheel.rawValue)
                    if let at = model.tires[wheel]?.at { Text(seen(at)) }
                }
            }
            Button("Read now", systemImage: "arrow.clockwise") { model.readTires() }.disabled(!model.isLive)
        } header: {
            Text("Tires")
        } footer: {
            Text("The sensors only answer after a short drive. They're read when you open this screen, and every 5 minutes while it's open. The two rear tires might be swapped.")
        }
    }

    @ViewBuilder private var codes: some View {
        Section {
            if let engine = model.engine {
                LabeledContent {
                    Text(engine.value.lightOn ? "On" : "Off").foregroundStyle(engine.value.lightOn ? .red : .green)
                } label: {
                    Text("Check engine light")
                    Text(seen(engine.at))
                }
                DisclosureGroup("Emissions self-tests: \(engine.value.monitors.filter(\.isComplete).count) of \(engine.value.monitors.count) done") {
                    ForEach(engine.value.monitors, id: \.self) { LabeledContent($0.name, value: $0.isComplete ? "Done" : "Not done") }
                }
            }
            if let progress = model.scanProgress {
                HStack { ProgressView(); Text(progress) }
            } else {
                Button("Scan for codes", systemImage: "magnifyingglass") { model.scanCodes() }.disabled(!model.isLive)
            }
        } header: {
            Text("Trouble codes")
        } footer: {
            Text("Live data pauses for about a minute. Clearing codes isn't possible yet: the adapter's command for it isn't known.")
        }
        if let scan = model.scan {
            Section {
                ForEach(scan.value, id: \.module) { report in
                    if report.codes.isEmpty {
                        LabeledContent(report.module.name, value: "No codes")
                    } else {
                        ForEach(report.codes, id: \.self) { code in
                            VStack(alignment: .leading) {
                                Text("\(code.code)  \(report.module.name)").bold()
                                Text(code.meaning).font(.subheadline)
                                Text(code.state).font(.caption).foregroundStyle(code.isActive ? .red : .secondary)
                            }
                        }
                    }
                }
            } header: {
                Text("Scanned \(seen(scan.at))")
            }
        }
    }
}
