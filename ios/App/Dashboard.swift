import DashCore
import Foundation

/// The dashboard pages on the head unit that are lists of text. Gauges get their values one by one instead.
extension DashModel {
    func sections(for page: String) -> [PanelSection]? {
        switch page {
        case "trips": tripSections
        case "runs": runSections
        case "car": tireSections + codeSections
        default: nil
        }
    }

    private var tripSections: [PanelSection] {
        [
            PanelSection("This drive", trips.drive.rows, note: isRecording ? nil : "Trips count only while a screen shows speed, rpm and airflow. Turn on recording on the iPhone's Trips screen to count everything."),
            PanelSection("Since fill-up", trips.tank.rows),
            PanelSection("Trip A", trips.tripA.rows),
            PanelSection("Earlier drives", trips.history.prefix(6).map { trip in
                [trip.start?.formatted(date: .abbreviated, time: .shortened) ?? "",
                 "\(trip.miles.formatted(.number.precision(.fractionLength(1)))) mi" + (trip.mpg.map { ", \($0.formatted(.number.precision(.fractionLength(1)))) mpg" } ?? "")]
            }),
        ]
    }

    private var runSections: [PanelSection] {
        func time(_ value: Double?) -> String { value.map { $0.formatted(.number.precision(.fractionLength(2))) + " s" } ?? "–" }
        func g(_ value: Double) -> String { value.formatted(.number.precision(.fractionLength(2))) + " g" }
        return [
            PanelSection(runs.status, [
                ["0-30 mph", time(runs.zeroTo30)],
                ["0-60 mph", time(runs.zeroTo60)],
                ["5-60 mph, rolling", time(runs.fiveTo60)],
                ["60-0 mph", time(runs.sixtyToZero)],
                ["Quarter mile", time(runs.quarterMile) + (runs.quarterMileMph.map { " at \(Int($0)) mph" } ?? "")],
            ]),
            PanelSection("Best", [["0-60 mph", time(runs.bestZeroTo60)], ["5-60 mph", time(runs.bestFiveTo60)]]),
            PanelSection("Peak g-force", [
                ["Speeding up", g(gMeter.peakForward)], ["Braking", g(gMeter.peakBraking)], ["Cornering", g(gMeter.peakSideways)],
            ], note: gMeter.isReady ? nil : "Learning how the phone is mounted: speed up and slow down a few times."),
        ]
    }

    private var tireSections: [PanelSection] {
        [PanelSection("Tires", Wheel.allCases.map { wheel in
            let tire = tires[wheel]
            return [wheel.rawValue, tire.map { "\($0.psi.formatted(.number.precision(.fractionLength(1)))) psi, \(seen($0.at))" } ?? "–"]
        }, note: "The sensors only answer after a short drive.", action: isLive ? .tires : nil, button: "Read now")]
    }

    private var codeSections: [PanelSection] {
        var rows: [[String]] = []
        if let engine { rows.append(["Check engine light", (engine.value.lightOn ? "On" : "Off") + ", \(seen(engine.at))"]) }
        for report in scan?.value ?? [] {
            if report.codes.isEmpty { rows.append([report.module.name, "No codes"]) }
            for code in report.codes { rows.append(["\(code.code)  \(report.module.name)", "\(code.meaning). \(code.state)"]) }
        }
        let note = scanProgress ?? scan.map { "Scanned \(seen($0.at)). Live data pauses for about a minute during a scan." }
        return [PanelSection("Trouble codes", rows, note: note, action: isLive && scanProgress == nil ? .scan : nil, button: "Scan for codes")]
    }

    private func seen(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
}
