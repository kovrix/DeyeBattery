import SwiftUI
import WidgetKit

// BatteryEntry и BatteryProvider лежат в Shared/BatteryTimelineProvider.swift: их делит виджет часов.

struct BatteryWidgetEntryView: View {
    let entry: BatteryEntry

    var body: some View {
        BatteryWidgetContent(state: entry.state) {
            RefreshButton()
        }
        .containerBackground(for: .widget) {
            Color(uiColor: .systemBackground)
        }
    }
}

struct BatteryWidget: Widget {
    nonisolated static let kind = "DeyeBatteryWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: BatteryProvider()) { entry in
            BatteryWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Батарея Deye")
        .description("Заряд и мощность батареи инвертора Deye.")
        .supportedFamilies([
            .systemSmall,
            .systemMedium,
            .accessoryCircular,
            .accessoryRectangular,
            .accessoryInline
        ])
    }
}

@main
struct DeyeBatteryWidgetBundle: WidgetBundle {
    var body: some Widget {
        BatteryWidget()
    }
}
