import Foundation

// Передача данных входа с iPhone на Apple Watch. Часы ходят в облако Deye сами, а Keychain и App Group
// между iPhone и часами не общие, поэтому ключи, токен и настройки едут через WatchConnectivity
// (сам канал — в App/PhoneWatchSync.swift и Watch/WatchReceiver.swift). Здесь только то, что проверяется тестами:
// состав данных, формат сообщения и применение на часах. Секреты нигде не логируем.

struct WatchPayload: Codable, Equatable, Sendable {
    var credentials: DeyeCredentials
    var token: StoredToken?
    var stationId: Int64?
    var stationName: String?
    var inverterSN: String?
    var invertBatterySign: Bool
    var batteryCapacityKWh: Double?
    var reservePercent: Double

    /// Данные телефона. nil, если ключи не заданы.
    static func make(secrets: SecretStore, shared: SharedStore) -> WatchPayload? {
        guard let credentials = secrets.loadCredentials() else { return nil }
        return WatchPayload(
            credentials: credentials,
            token: secrets.loadToken(),
            stationId: shared.stationId,
            stationName: shared.stationName,
            inverterSN: shared.inverterSN,
            invertBatterySign: shared.invertBatterySign,
            batteryCapacityKWh: shared.batteryCapacityKWh,
            reservePercent: shared.reservePercent
        )
    }

    /// Кладёт данные в Keychain и настройки часов.
    func apply(secrets: SecretStore, shared: SharedStore) {
        let previous = secrets.loadCredentials()
        try? secrets.saveCredentials(credentials)
        if previous?.fingerprint != credentials.fingerprint {
            // Другой аккаунт или ключи: прежние токен, блокировка входа и показания больше не годятся.
            secrets.deleteToken()
            shared.clearAuthFailure()
            shared.lastSnapshot = nil
        }
        // Токен телефона берём, только если он новее того, что часы уже получили сами.
        if let token, token.issuedAt >= (secrets.loadToken()?.issuedAt ?? .distantPast) {
            try? secrets.saveToken(token)
        }
        shared.stationId = stationId
        shared.stationName = stationName
        shared.inverterSN = inverterSN
        shared.invertBatterySign = invertBatterySign
        shared.batteryCapacityKWh = batteryCapacityKWh
        shared.reservePercent = reservePercent
    }

    /// Ключи на телефоне удалены: часы тоже забывают всё.
    static func wipe(secrets: SecretStore, shared: SharedStore) {
        secrets.deleteCredentials()
        secrets.deleteToken()
        shared.clearAuthFailure()
        shared.stationId = nil
        shared.stationName = nil
        shared.inverterSN = nil
        shared.lastSnapshot = nil
        shared.lastErrorMessage = nil
    }
}

/// Сообщение телефона часам.
enum WatchCommand: Equatable, Sendable {
    case update(WatchPayload)
    case wipe

    static let version = 1
    static let digestKey = "digest"
    private static let versionKey = "v"
    private static let kindKey = "kind"
    private static let payloadKey = "payload"

    private static func encode(_ payload: WatchPayload) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return (try? encoder.encode(payload)) ?? Data()
    }

    /// Отпечаток сообщения: по нему телефон понимает, что часам уже отправлено ровно это.
    var digest: String {
        switch self {
        case .update(let payload): return Self.encode(payload).base64EncodedString().sha256Hex
        case .wipe: return "wipe"
        }
    }

    /// Словарь для transferUserInfo: только типы, которые понимает WatchConnectivity (строки, числа, Data).
    var userInfo: [String: Any] {
        var info: [String: Any] = [Self.versionKey: Self.version, Self.digestKey: digest]
        switch self {
        case .update(let payload):
            info[Self.kindKey] = "update"
            info[Self.payloadKey] = Self.encode(payload)
        case .wipe:
            info[Self.kindKey] = "wipe"
        }
        return info
    }

    init?(userInfo: [String: Any]) {
        guard (userInfo[Self.versionKey] as? Int) == Self.version,
              let kind = userInfo[Self.kindKey] as? String else { return nil }
        switch kind {
        case "wipe":
            self = .wipe
        case "update":
            guard let data = userInfo[Self.payloadKey] as? Data,
                  let payload = try? JSONDecoder().decode(WatchPayload.self, from: data) else { return nil }
            self = .update(payload)
        default:
            return nil
        }
    }

    /// Применяет сообщение на часах.
    func apply(secrets: SecretStore, shared: SharedStore) {
        switch self {
        case .update(let payload): payload.apply(secrets: secrets, shared: shared)
        case .wipe: WatchPayload.wipe(secrets: secrets, shared: shared)
        }
    }
}

/// Просьба часов к телефону: «ключей нет, пришли заново». Нужна после переустановки приложения на часах:
/// телефон помнит, что уже отправлял, и сам повторно не пришлёт.
enum WatchRequest {
    static let userInfo: [String: Any] = ["v": WatchCommand.version, "kind": "need"]

    static func isRequest(_ userInfo: [String: Any]) -> Bool {
        (userInfo["v"] as? Int) == WatchCommand.version && (userInfo["kind"] as? String) == "need"
    }
}
