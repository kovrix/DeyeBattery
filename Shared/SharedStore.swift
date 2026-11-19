import Foundation

enum AppGroup {
    /// Общая группа приложения, виджетов и часов. Префикс задаётся при сборке (см. BundleConfig).
    static let id = BundleConfig.appGroupID()
}

/// Запись о неудачном входе: пока она свежая и данные входа не менялись,
/// повторно логиниться не пытаемся (защита аккаунта от блокировки).
struct AuthFailure: Codable, Equatable, Sendable {
    var at: Date
    var fingerprint: String
    var message: String
}

/// Несекретные настройки и последний снимок. Лежат в App Group, чтобы их видели и приложение, и виджет.
final class SharedStore: @unchecked Sendable {
    private let defaults: UserDefaults

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults ?? UserDefaults(suiteName: AppGroup.id) ?? .standard
    }

    private enum Key {
        static let stationId = "stationId"
        static let stationName = "stationName"
        static let invertBatterySign = "invertBatterySign"
        static let demoMode = "demoMode"
        static let lastSnapshot = "lastSnapshot"
        static let lastError = "lastErrorMessage"
        static let authFailure = "authFailure"
    }

    var stationId: Int64? {
        get { (defaults.object(forKey: Key.stationId) as? NSNumber)?.int64Value }
        set {
            if let newValue {
                defaults.set(NSNumber(value: newValue), forKey: Key.stationId)
            } else {
                defaults.removeObject(forKey: Key.stationId)
            }
        }
    }

    var stationName: String? {
        get { defaults.string(forKey: Key.stationName) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.stationName)
            } else {
                defaults.removeObject(forKey: Key.stationName)
            }
        }
    }

    /// Развернуть направление заряд/разряд, если облако присылает знак наоборот.
    var invertBatterySign: Bool {
        get { defaults.bool(forKey: Key.invertBatterySign) }
        set { defaults.set(newValue, forKey: Key.invertBatterySign) }
    }

    /// Показывать демо-данные вместо облака (для проверки виджета без ключей).
    var demoMode: Bool {
        get { defaults.bool(forKey: Key.demoMode) }
        set { defaults.set(newValue, forKey: Key.demoMode) }
    }

    /// Ёмкость батареи, кВт·ч (для оценки «на сколько хватит»).
    var batteryCapacityKWh: Double? {
        get { (defaults.object(forKey: "batteryCapacityKWh") as? NSNumber)?.doubleValue }
        set {
            if let newValue { defaults.set(newValue, forKey: "batteryCapacityKWh") } else { defaults.removeObject(forKey: "batteryCapacityKWh") }
        }
    }

    /// Заряд, ниже которого инвертор батарею не разряжает, %.
    var reservePercent: Double {
        get { (defaults.object(forKey: "reservePercent") as? NSNumber)?.doubleValue ?? 20 }
        set { defaults.set(newValue, forKey: "reservePercent") }
    }

    /// Для какой даты окончания подписи уже поставлено напоминание (секунды с 1970),
    /// чтобы не ставить его при каждом запуске.
    var signingReminderFor: Double? {
        get { (defaults.object(forKey: "signingReminderFor") as? NSNumber)?.doubleValue }
        set {
            if let newValue { defaults.set(newValue, forKey: "signingReminderFor") } else { defaults.removeObject(forKey: "signingReminderFor") }
        }
    }

    /// Отпечаток данных входа, уже доставленных на Apple Watch (см. WatchSync.swift).
    var watchSyncedDigest: String? {
        get { defaults.string(forKey: "watchSyncedDigest") }
        set {
            if let newValue { defaults.set(newValue, forKey: "watchSyncedDigest") } else { defaults.removeObject(forKey: "watchSyncedDigest") }
        }
    }

    /// Серийный номер инвертора (для device/latest), чтобы не запрашивать список устройств каждый раз.
    var inverterSN: String? {
        get { defaults.string(forKey: "inverterSN") }
        set {
            if let newValue { defaults.set(newValue, forKey: "inverterSN") } else { defaults.removeObject(forKey: "inverterSN") }
        }
    }

    var lastErrorMessage: String? {
        get { defaults.string(forKey: Key.lastError) }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.lastError)
            } else {
                defaults.removeObject(forKey: Key.lastError)
            }
        }
    }

    var lastSnapshot: BatterySnapshot? {
        get { decode(Key.lastSnapshot) }
        set { encode(newValue, key: Key.lastSnapshot) }
    }

    var authFailure: AuthFailure? {
        get { decode(Key.authFailure) }
        set { encode(newValue, key: Key.authFailure) }
    }

    func clearAuthFailure() { authFailure = nil }

    // MARK: - JSON

    private func decode<T: Decodable>(_ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func encode<T: Encodable>(_ value: T?, key: String) {
        if let value, let data = try? JSONEncoder().encode(value) {
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}
