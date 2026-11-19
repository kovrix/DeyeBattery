import Foundation

// Модели ответов DeyeCloud OpenAPI (схема: eu1-developer.deyecloud.com/v2/api-docs).
// Реальных ответов мы не видели, поэтому декодирование терпимое: числа могут прийти
// строками, время — ISO-8601 или эпохой, лишние и пропущенные поля не роняют разбор.

// MARK: - Терпимое декодирование

extension KeyedDecodingContainer {
    func flexibleDouble(_ key: Key) -> Double? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return value }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    func flexibleInt64(_ key: Key) -> Int64? {
        if let value = try? decodeIfPresent(Int64.self, forKey: key) { return value }
        if let value = try? decodeIfPresent(Double.self, forKey: key), value.isFinite {
            return Int64(exactly: value.rounded())
        }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            return Int64(text.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return nil
    }

    func flexibleString(_ key: Key) -> String? {
        if let text = try? decodeIfPresent(String.self, forKey: key) { return text }
        if let value = try? decodeIfPresent(Int64.self, forKey: key) { return String(value) }
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return String(value) }
        return nil
    }

    func flexibleBool(_ key: Key) -> Bool? {
        if let value = try? decodeIfPresent(Bool.self, forKey: key) { return value }
        if let text = try? decodeIfPresent(String.self, forKey: key) {
            switch text.lowercased() {
            case "true", "1": return true
            case "false", "0": return false
            default: return nil
            }
        }
        if let value = try? decodeIfPresent(Int.self, forKey: key) { return value != 0 }
        return nil
    }

    func flexibleDate(_ key: Key) -> Date? {
        if let value = try? decodeIfPresent(Double.self, forKey: key) { return FlexibleDate.parse(epoch: value) }
        if let text = try? decodeIfPresent(String.self, forKey: key) { return FlexibleDate.parse(string: text) }
        return nil
    }
}

enum FlexibleDate {
    /// Эпоха в секундах или миллисекундах (определяем по величине числа).
    static func parse(epoch value: Double) -> Date? {
        guard value.isFinite, value > 0 else { return nil }
        return Date(timeIntervalSince1970: value > 1e11 ? value / 1000 : value)
    }

    /// ISO-8601 (с долями секунды или без), эпоха в виде строки, Java-стиль пояса «+0000».
    /// Строки без часового пояса не разбираем: лучше не знать время, чем ошибиться на часы.
    static func parse(string raw: String) -> Date? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        if let number = Double(text) { return parse(epoch: number) }

        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }

        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        if let date = plain.date(from: text) { return date }

        for format in ["yyyy-MM-dd'T'HH:mm:ss.SSSZ", "yyyy-MM-dd'T'HH:mm:ssZ"] {
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}

/// Элемент массива, ошибка разбора которого не ломает весь массив.
struct Lossy<T: Decodable>: Decodable {
    let value: T?

    init(from decoder: Decoder) throws {
        value = try? T(from: decoder)
    }
}

// MARK: - POST /v1.0/account/token

struct TokenResponse: Decodable {
    var success: Bool
    var code: String?
    var msg: String?
    var accessToken: String?
    var expiresInSeconds: TimeInterval?

    private enum Keys: String, CodingKey {
        case success, code, msg, accessToken, expiresIn
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        code = container.flexibleString(.code)
        msg = container.flexibleString(.msg)
        success = container.flexibleBool(.success) ?? (code == nil || code == "1000000")
        accessToken = container.flexibleString(.accessToken)
        expiresInSeconds = container.flexibleDouble(.expiresIn)
    }
}

// MARK: - POST /v1.0/station/list

struct StationListResponse: Decodable {
    struct Station: Decodable, Equatable {
        var id: Int64
        var name: String?
        var batterySOC: Double?
        var lastUpdateTime: Date?
        var connectionStatus: String?

        private enum Keys: String, CodingKey {
            case id, name, batterySOC, lastUpdateTime, connectionStatus
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            guard let id = container.flexibleInt64(.id) else {
                throw DecodingError.keyNotFound(
                    Keys.id,
                    DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "У станции нет id")
                )
            }
            self.id = id
            name = container.flexibleString(.name)
            batterySOC = container.flexibleDouble(.batterySOC)
            lastUpdateTime = container.flexibleDate(.lastUpdateTime)
            connectionStatus = container.flexibleString(.connectionStatus)
        }
    }

    var success: Bool
    var code: String?
    var msg: String?
    var stations: [Station]

    private enum Keys: String, CodingKey {
        case success, code, msg, stationList
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        code = container.flexibleString(.code)
        msg = container.flexibleString(.msg)
        success = container.flexibleBool(.success) ?? (code == nil || code == "1000000")
        let items = try? container.decodeIfPresent([Lossy<Station>].self, forKey: .stationList)
        stations = (items ?? []).compactMap { $0.value }
    }
}

// MARK: - POST /v1.0/station/latest

struct StationLatestResponse: Decodable {
    var success: Bool
    var code: String?
    var msg: String?
    var generationPower: Double?
    var gridPower: Double?
    var consumptionPower: Double?
    var purchasePower: Double?
    var wirePower: Double?
    var chargePower: Double?
    var dischargePower: Double?
    var batteryPower: Double?
    var batterySOC: Double?
    var lastUpdateTime: Date?

    private enum Keys: String, CodingKey {
        case success, code, msg
        case generationPower, gridPower, consumptionPower, purchasePower, wirePower
        case chargePower, dischargePower, batteryPower, batterySOC, lastUpdateTime
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        code = container.flexibleString(.code)
        msg = container.flexibleString(.msg)
        success = container.flexibleBool(.success) ?? (code == nil || code == "1000000")
        generationPower = container.flexibleDouble(.generationPower)
        gridPower = container.flexibleDouble(.gridPower)
        consumptionPower = container.flexibleDouble(.consumptionPower)
        purchasePower = container.flexibleDouble(.purchasePower)
        wirePower = container.flexibleDouble(.wirePower)
        chargePower = container.flexibleDouble(.chargePower)
        dischargePower = container.flexibleDouble(.dischargePower)
        batteryPower = container.flexibleDouble(.batteryPower)
        batterySOC = container.flexibleDouble(.batterySOC)
        lastUpdateTime = container.flexibleDate(.lastUpdateTime)
    }
}

extension StationLatestResponse {
    /// Собирает снимок. Возвращает nil, если заряда (SOC) нет ни в этом ответе, ни в запасном значении.
    func snapshot(
        stationName: String?,
        fetchedAt: Date,
        invertBatterySign: Bool,
        socFallback: Double? = nil,
        updatedFallback: Date? = nil
    ) -> BatterySnapshot? {
        guard let soc = batterySOC ?? socFallback else { return nil }
        return BatterySnapshot(
            socPercent: soc,
            batteryNetW: netBatteryPower(invert: invertBatterySign),
            loadW: consumptionPower,
            pvW: generationPower,
            gridW: gridPower ?? purchasePower,
            sourceUpdatedAt: lastUpdateTime ?? updatedFallback,
            fetchedAt: fetchedAt,
            stationName: stationName
        )
    }

    /// Чистая мощность батареи: плюс — заряд, минус — разряд.
    /// Предпочитаем явные chargePower/dischargePower. Если их нет или обе нулевые,
    /// берём batteryPower, считая положительное значение разрядом (допущение,
    /// проверяется на экране диагностики), а `invert` разворачивает итоговый знак.
    func netBatteryPower(invert: Bool) -> Double? {
        guard let net = rawNetBatteryPower() else { return nil }
        return invert ? -net : net
    }

    private func rawNetBatteryPower() -> Double? {
        let charge = chargePower.map { abs($0) }
        let discharge = dischargePower.map { abs($0) }
        if (charge ?? 0) > 0 || (discharge ?? 0) > 0 {
            return (charge ?? 0) - (discharge ?? 0)
        }
        if let raw = batteryPower, raw != 0 {
            return -raw
        }
        if charge != nil || discharge != nil || batteryPower != nil {
            return 0
        }
        return nil
    }
}

// MARK: - POST /v1.0/device/latest

/// Показания инвертора из device/latest. Все значения приходят в одном ответе, то есть с одного момента,
/// поэтому из них собирается согласованный снимок. Станция (station/latest) обновляется с другой задержкой,
/// и смесь двух источников даёт цифры, которые не сходятся: например, заряд батареи больше мощности из сети.
struct DeviceLatestReading: Equatable, Sendable {
    /// Пары «ключ — значение» как их отдаёт облако: «SOC» → «97», «BatteryPower» → «-969».
    var values: [String: String]
    /// Время измерения по версии облака (collectionTime).
    var collectedAt: Date?

    init(values: [String: String], collectedAt: Date? = nil) {
        self.values = values
        self.collectedAt = collectedAt
    }

    /// nil, если показаний нет: у устройства без свежих данных облако отдаёт пустой список, а не ошибку.
    init?(data: Data) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let device = (root["deviceDataList"] as? [[String: Any]])?.first,
              let list = device["dataList"] as? [[String: Any]] else { return nil }
        var values: [String: String] = [:]
        for item in list {
            guard let key = item["key"] as? String else { continue }
            if let text = item["value"] as? String {
                values[key] = text
            } else if let number = item["value"] as? NSNumber {
                values[key] = number.stringValue
            }
        }
        guard !values.isEmpty else { return nil }
        self.values = values
        switch device["collectionTime"] {
        case let number as NSNumber: collectedAt = FlexibleDate.parse(epoch: number.doubleValue)
        case let text as String: collectedAt = FlexibleDate.parse(string: text)
        default: collectedAt = nil
        }
    }

    func number(_ key: String) -> Double? {
        guard let text = values[key],
              let value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines)),
              value.isFinite else { return nil }
        return value
    }

    /// Заряд батареи, %. BMSSOC — запасной ключ.
    var soc: Double? { number("SOC") ?? number("BMSSOC") }

    /// Чистая мощность батареи: плюс — заряд, минус — разряд. У инвертора знак обратный: BatteryPower
    /// отрицательный при заряде (подтверждено на живых данных: −969 Вт при росте заряда). `invert` разворачивает итог.
    func netBatteryPower(invert: Bool) -> Double? {
        guard let raw = number("BatteryPower") else { return nil }
        let net = invert ? raw : -raw
        return net == 0 ? 0 : net
    }

    /// Выработка панелей, Вт: общая, а если её нет — сумма по входам PV1–PV3.
    var pvW: Double? {
        if let total = number("TotalDCInputPower") { return total }
        let inputs = (1...3).compactMap { number("DCPowerPV\($0)") }
        return inputs.isEmpty ? nil : inputs.reduce(0, +)
    }

    /// Собирает снимок целиком из одного ответа. Нужны заряд, мощность батареи и нагрузка резерва (UPSLoadPower).
    /// Если инвертор не отдаёт один из ключей (другая модель), возвращает nil: тогда берём станцию целиком,
    /// а не смешиваем два источника.
    func snapshot(stationName: String?, fetchedAt: Date, invertBatterySign: Bool) -> BatterySnapshot? {
        guard let soc,
              let battery = netBatteryPower(invert: invertBatterySign),
              let load = number("UPSLoadPower") else { return nil }
        return BatterySnapshot(
            socPercent: soc,
            batteryNetW: battery,
            loadW: load,
            pvW: pvW,
            gridW: number("TotalGridPower"),
            sourceUpdatedAt: collectedAt,
            fetchedAt: fetchedAt,
            stationName: stationName
        )
    }

    /// Ключевые показания для экрана диагностики.
    var summary: String {
        var lines = ["SOC", "BatteryPower", "UPSLoadPower", "TotalGridPower", "TotalDCInputPower"]
            .map { "\($0)=\(values[$0] ?? "—")" }
        lines.append("collectionTime=\(collectedAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "—")")
        return lines.joined(separator: "\n")
    }
}
