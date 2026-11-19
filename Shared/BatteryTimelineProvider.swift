import WidgetKit

// Запись и провайдер таймлайна: общие для виджета iPhone и виджета часов.

struct BatteryEntry: TimelineEntry {
    let date: Date
    let state: BatteryViewState
}

struct BatteryProvider: TimelineProvider {
    func placeholder(in context: Context) -> BatteryEntry {
        let now = Date()
        return BatteryEntry(date: now, state: .data(DemoData.snapshot(now: now), now: now, isOffline: false))
    }

    func getSnapshot(in context: Context, completion: @escaping (BatteryEntry) -> Void) {
        // В галерее виджетов показываем демо-данные, без сети.
        if context.isPreview {
            completion(placeholder(in: context))
            return
        }
        Task {
            let now = Date()
            let outcome = await BatteryLoader().load()
            let plan = TimelineBuilder.plan(for: outcome, now: now)
            let first = plan.items[0]
            completion(BatteryEntry(date: first.date, state: first.state))
        }
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<BatteryEntry>) -> Void) {
        Task {
            let now = Date()
            let outcome = await BatteryLoader().load()
            let plan = TimelineBuilder.plan(for: outcome, now: now)
            let entries = plan.items.map { BatteryEntry(date: $0.date, state: $0.state) }
            completion(Timeline(entries: entries, policy: .after(plan.reloadAt)))
        }
    }
}
