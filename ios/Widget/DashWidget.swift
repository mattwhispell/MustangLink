import SwiftUI
import WidgetKit

@main
struct DashWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: DashAttributes.self) { context in
            DashActivityView(state: context.state, isStale: context.isStale)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.bottom) {
                    DashTile(state: context.state, isStale: context.isStale)
                }
            } compactLeading: {
                IslandValue(context: context, index: 0)
            } compactTrailing: {
                IslandValue(context: context, index: 1)
            } minimal: {
                Image(systemName: "car")
            }
        }
        // The small family is the one CarPlay shows.
        .supplementalActivityFamilies([.small])
    }
}

private struct DashActivityView: View {
    @Environment(\.activityFamily) private var family
    let state: DashAttributes.ContentState
    let isStale: Bool

    var body: some View {
        DashTile(state: state, isStale: isStale).padding(family == .small ? 4 : 16)
    }
}

private struct IslandValue: View {
    let context: ActivityViewContext<DashAttributes>
    let index: Int

    var body: some View {
        if !context.isStale, context.state.message == nil, context.state.cells.indices.contains(index) {
            let cell = context.state.cells[index]
            Text(cell.value + (cell.unit == "°F" ? "°" : "")).monospacedDigit().accessibilityLabel("\(cell.name) \(cell.value) \(cell.unit)")
        } else {
            Image(systemName: index == 0 ? "car" : "ellipsis")
        }
    }
}
