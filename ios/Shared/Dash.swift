import ActivityKit
import SwiftUI

struct DashAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// Shown instead of the gauges while there is no data, for example "Waiting for the car".
        var message: String?
        var cells: [Cell]
    }

    struct Cell: Codable, Hashable {
        var name: String
        var value: String
        var unit: String
    }
}

/// The four gauges as CarPlay shows them.
struct DashTile: View {
    let state: DashAttributes.ContentState
    /// The app stopped updating, so the numbers can't be trusted.
    var isStale = false

    var body: some View {
        if isStale || state.message != nil {
            Label(isStale ? "Gauges paused" : state.message ?? "", systemImage: "car")
                .font(.headline)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            Grid(horizontalSpacing: 8, verticalSpacing: 4) {
                ForEach([0, 2], id: \.self) { row in
                    GridRow {
                        ForEach(Array(state.cells.dropFirst(row).prefix(2).enumerated()), id: \.offset) { DashCell(cell: $0.element) }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct DashCell: View {
    let cell: DashAttributes.Cell

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Text(cell.value).font(.title2.bold().monospacedDigit())
                Text(cell.unit).font(.caption2).foregroundStyle(.secondary)
            }
            Text(cell.name).font(.caption2).foregroundStyle(.secondary)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }
}
