import Foundation

/// Сводка по батарее: её показывают и приложение, и виджет.
struct BatterySnapshot: Codable, Equatable, Sendable {
    /// Заряд батареи, %.
    var socPercent: Double
    /// Чистая мощность батареи, Вт: плюс — идёт заряд, минус — разряд. nil — неизвестно.
    var batteryNetW: Double?
    /// Потребление дома, Вт.
    var loadW: Double?
    /// Выработка солнечных панелей, Вт.
    var pvW: Double?
    /// Обмен с сетью, Вт (знак как в ответе облака).
    var gridW: Double?
    /// Время данных по версии облака Deye (если облако его вернуло).
    var sourceUpdatedAt: Date?
    /// Когда мы получили эти данные.
    var fetchedAt: Date
    var stationName: String?
    /// Ёмкость батареи, кВт·ч, и минимальный заряд, %: нужны для оценки «на сколько хватит».
    var capacityKWh: Double?
    var reservePercent: Double?
}

enum BatteryDirection: Equatable, Sendable {
    case charging, discharging, idle, unknown

    var title: String {
        switch self {
        case .charging: return "заряд"
        case .discharging: return "разряд"
        case .idle: return "ожидание"
        case .unknown: return "—"
        }
    }

    var arrow: String {
        switch self {
        case .charging: return "↑"
        case .discharging: return "↓"
        case .idle: return "•"
        case .unknown: return ""
        }
    }

    var symbolName: String {
        switch self {
        case .charging: return "bolt.fill"
        case .discharging: return "arrow.down"
        case .idle: return "pause.fill"
        case .unknown: return "questionmark"
        }
    }
}

extension BatterySnapshot {
    /// Мощность ниже порога считаем «ожиданием».
    static let idleThresholdW: Double = 20
    /// Данные старше этого возраста помечаем как устаревшие.
    static let staleAfter: TimeInterval = 15 * 60

    var clampedSOC: Double { min(100, max(0, socPercent)) }

    var direction: BatteryDirection {
        guard let watts = batteryNetW else { return .unknown }
        if watts > Self.idleThresholdW { return .charging }
        if watts < -Self.idleThresholdW { return .discharging }
        return .idle
    }

    /// Момент, от которого считаем возраст данных.
    var dataTimestamp: Date { sourceUpdatedAt ?? fetchedAt }

    func age(at now: Date) -> TimeInterval { max(0, now.timeIntervalSince(dataTimestamp)) }

    func isStale(at now: Date) -> Bool { age(at: now) > Self.staleAfter }

    /// Время до полного заряда, ч (при заряде и заданной ёмкости). Реально дольше: у батареи мощность падает к 100%.
    var chargeHours: Double? {
        guard direction == .charging, let watts = batteryNetW, let capacity = capacityKWh, capacity > 0, clampedSOC < 99.5 else { return nil }
        return (100 - clampedSOC) / 100 * capacity * 1000 / watts
    }

    /// Что сейчас питает дом. Облако этого не отдаёт, поэтому вывод косвенный:
    /// разряд — батарея; выработка панелей — солнце; иначе (заряд или ожидание без солнца) — сеть.
    var activeSources: Set<PowerSource> {
        var sources: Set<PowerSource> = []
        let pv = pvW ?? 0
        if pv > 20 { sources.insert(.solar) }
        if direction == .discharging {
            sources.insert(.battery)
        } else if sources.isEmpty || (direction == .charging && (batteryNetW ?? 0) > pv + 20) {
            sources.insert(.grid)
        }
        return sources
    }

    /// Таймер для показа: «хватит» при разряде, «до 100%» при заряде.
    var estimate: BatteryEstimate? {
        if let hours = runtimeHours { return BatteryEstimate(isCharging: false, hours: hours) }
        if let hours = chargeHours { return BatteryEstimate(isCharging: true, hours: hours) }
        return nil
    }

    /// Потребление из сети. Если инвертор отдал мощность сети (TotalGridPower) и она заметна, берём её как есть.
    /// Иначе (сети нет или дом на батарее) считаем сами: нагрузка дома плюс заряд батареи.
    var totalDrawW: Double? {
        if let grid = gridW, grid > 50 { return grid }
        guard let load = loadW else { return nil }
        return load + max(0, batteryNetW ?? 0)
    }

    /// Сколько часов хватит батареи при текущем разряде. nil, если не разряд или нет ёмкости.
    var runtimeHours: Double? {
        guard direction == .discharging, let watts = batteryNetW, let usable = usableWh else { return nil }
        return usable / abs(watts)
    }

    /// На сколько хватит батареи при любом состоянии (для часов): при разряде — по разряду, иначе — по нагрузке
    /// дома, как будто свет пропал прямо сейчас. Собственное потребление инвертора сюда не входит, поэтому без
    /// света реальное время чуть меньше. nil без ёмкости или без заметной нагрузки.
    var backupRuntimeHours: Double? {
        if direction == .discharging { return runtimeHours }
        guard let load = loadW, load > Self.idleThresholdW, let usable = usableWh else { return nil }
        return usable / load
    }

    /// Энергия батареи выше минимального заряда, Вт·ч. nil без ёмкости.
    private var usableWh: Double? {
        guard let capacity = capacityKWh, capacity > 0 else { return nil }
        return max(0, (clampedSOC - (reservePercent ?? 0)) / 100 * capacity * 1000)
    }
}

/// Результат загрузки данных.
enum LoadOutcome: Equatable, Sendable {
    case fresh(BatterySnapshot)
    case demo(BatterySnapshot)
    case offline(cached: BatterySnapshot?, message: String)
    case needsSetup
}

/// Что рисуем в виджете или приложении.
enum BatteryViewState: Equatable, Sendable {
    case data(BatterySnapshot, now: Date, isOffline: Bool)
    case needsSetup
    case unavailable(String)
}

extension LoadOutcome {
    func viewState(now: Date) -> BatteryViewState {
        switch self {
        case .fresh(let snapshot), .demo(let snapshot):
            return .data(snapshot, now: now, isOffline: false)
        case .offline(let cached, let message):
            if let cached { return .data(cached, now: now, isOffline: true) }
            return .unavailable(message)
        case .needsSetup:
            return .needsSetup
        }
    }
}

struct BatteryEstimate: Equatable, Sendable {
    let isCharging: Bool
    let hours: Double
    var title: String { isCharging ? "до 100%" : "хватит" }
    var text: String { Fmt.duration(hours: hours) }
}

enum PowerSource: Equatable, Sendable { case grid, battery, solar }
