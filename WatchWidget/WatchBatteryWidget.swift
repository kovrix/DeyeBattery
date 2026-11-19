import SwiftUI
import WidgetKit

struct WatchBatteryWidgetEntryView: View {
    let entry: BatteryEntry

    var body: some View {
        BatteryWidgetContent(state: entry.state) { EmptyView() }
            // Стандартная подложка карточки в Smart Stack (watchOS 10).
            .containerBackground(.fill.tertiary, for: .widget)
    }
}

/// Комплекшн на циферблат и карточка в Smart Stack. Данные запрашивает сам, без iPhone рядом
/// (через Wi-Fi, LTE или телефон, если он поблизости).
struct WatchBatteryWidget: Widget {
    nonisolated static let kind = "DeyeBatteryWatchWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: Self.kind, provider: BatteryProvider()) { entry in
            WatchBatteryWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("Батарея Deye")
        .description("Заряд и потребление.")
        .supportedFamilies([
            .accessoryCircular,
            .accessoryCorner,
            .accessoryRectangular,
            .accessoryInline
        ])
    }
}

@main
struct DeyeBatteryWatchWidgetBundle: WidgetBundle {
    var body: some Widget {
        WatchBatteryWidget()
    }
}
