import Foundation

struct TimelineItem: Equatable, Sendable {
    var date: Date
    var state: BatteryViewState
}

struct TimelinePlan: Equatable, Sendable {
    var items: [TimelineItem]
    /// Когда просить у системы новый таймлайн.
    var reloadAt: Date
}

/// Превращает результат загрузки в таймлайн виджета.
/// Записи идут с шагом 5 минут (меньше система не уважает): так «обновлено N мин назад»
/// и пометка об устаревших данных меняются сами, без траты бюджета обновлений.
enum TimelineBuilder {
    static let entrySpacing: TimeInterval = 5 * 60
    static let entryCount = 3
    static let freshReload: TimeInterval = 15 * 60
    static let offlineReload: TimeInterval = 10 * 60
    static let setupReload: TimeInterval = 30 * 60

    static func plan(for outcome: LoadOutcome, now: Date) -> TimelinePlan {
        switch outcome {
        case .fresh(let snapshot), .demo(let snapshot):
            return plan(snapshot: snapshot, offline: false, now: now, reloadIn: freshReload)
        case .offline(let cached, let message):
            guard let cached else {
                return TimelinePlan(
                    items: [TimelineItem(date: now, state: .unavailable(message))],
                    reloadAt: now.addingTimeInterval(offlineReload)
                )
            }
            return plan(snapshot: cached, offline: true, now: now, reloadIn: offlineReload)
        case .needsSetup:
            return TimelinePlan(
                items: [TimelineItem(date: now, state: .needsSetup)],
                reloadAt: now.addingTimeInterval(setupReload)
            )
        }
    }

    private static func plan(snapshot: BatterySnapshot, offline: Bool, now: Date, reloadIn: TimeInterval) -> TimelinePlan {
        let items = (0..<entryCount).map { index -> TimelineItem in
            let date = now.addingTimeInterval(Double(index) * entrySpacing)
            return TimelineItem(date: date, state: .data(snapshot, now: date, isOffline: offline))
        }
        return TimelinePlan(items: items, reloadAt: now.addingTimeInterval(reloadIn))
    }
}

/// Загружает данные для виджета и приложения: демо, настройка, свежие данные или кэш при ошибке.
struct BatteryLoader: Sendable {
    let secrets: SecretStore
    let shared: SharedStore
    let transport: HTTPTransport
    let clock: @Sendable () -> Date

    init(
        secrets: SecretStore = KeychainSecretStore(),
        shared: SharedStore = SharedStore(),
        transport: HTTPTransport = URLSessionTransport(),
        clock: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.secrets = secrets
        self.shared = shared
        self.transport = transport
        self.clock = clock
    }

    func load() async -> LoadOutcome {
        let now = clock()
        if shared.demoMode { return .demo(DemoData.snapshot(now: now)) }
        guard secrets.loadCredentials() != nil else { return .needsSetup }

        let client = DeyeCloudClient(secrets: secrets, shared: shared, transport: transport, now: clock)
        do {
            var snapshot = try await client.fetchSnapshot()
            snapshot.capacityKWh = shared.batteryCapacityKWh
            snapshot.reservePercent = shared.reservePercent
            shared.lastSnapshot = snapshot
            shared.lastErrorMessage = nil
            return .fresh(snapshot)
        } catch {
            let message = DeyeCloudClient.message(for: error)
            shared.lastErrorMessage = message
            return .offline(cached: shared.lastSnapshot, message: message)
        }
    }
}
