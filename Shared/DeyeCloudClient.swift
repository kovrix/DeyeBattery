import Foundation

// Клиент DeyeCloud OpenAPI. Только чтение: эндпоинты управления (/v1.0/order/...) не используются.
// ВАЖНО: ничего из запросов и ответов не логируем — в них ключи и данные аккаунта.

// MARK: - Транспорт

protocol HTTPTransport: Sendable {
    /// Возвращает тело ответа и HTTP-статус.
    func send(_ request: URLRequest) async throws -> (Data, Int)
}

struct URLSessionTransport: HTTPTransport {
    private let session: URLSession

    init(timeout: TimeInterval = 12) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout * 2
        configuration.waitsForConnectivity = false
        session = URLSession(configuration: configuration)
    }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw DeyeError.badResponse }
        return (data, http.statusCode)
    }
}

// MARK: - Ошибки

enum DeyeError: Error, Equatable, LocalizedError {
    case notConfigured
    case invalidBaseURL
    case http(Int)
    case api(code: String?, message: String?)
    case badResponse
    case noStations
    case noBatteryData
    case network(String)
    case authBlocked(message: String, retryInMinutes: Int)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            return "Ключи Deye не заданы. Откройте приложение → Настройки."
        case .invalidBaseURL:
            return "Некорректный Base URL: нужен адрес вида https://…"
        case .http(let status):
            return "Сервер Deye ответил HTTP \(status)."
        case .api(let code, let message):
            return "Deye API: \(message ?? "ошибка") (код \(code ?? "—"))."
        case .badResponse:
            return "Неожиданный ответ сервера Deye."
        case .noStations:
            return "В аккаунте Deye нет станций."
        case .noBatteryData:
            return "В ответе Deye нет заряда батареи (SOC)."
        case .network(let reason):
            return "Нет связи: \(reason)."
        case .authBlocked(let message, let minutes):
            return "Вход в Deye Cloud не удался («\(message)»). Проверьте данные в Настройках; повтор через \(minutes) мин."
        }
    }

    /// Похоже ли на проблему с токеном (а не с данными).
    var looksLikeAuthFailure: Bool {
        switch self {
        case .http(let status):
            return status == 401 || status == 403
        case .api(let code, let message):
            let text = "\(code ?? "") \(message ?? "")".lowercased()
            return ["token", "unauthor", "expired", "auth", "login"].contains { text.contains($0) }
        default:
            return false
        }
    }
}

// MARK: - Base URL

enum BaseURL {
    /// Убирает пробелы и хвостовой «/», требует https и хост.
    static func normalize(_ text: String) -> String? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        guard let components = URLComponents(string: value),
              components.scheme?.lowercased() == "https",
              let host = components.host, !host.isEmpty else { return nil }
        return value
    }

    /// Наш хост — deyecloud.com или его поддомен. Остальные хосты допустимы, но приложение предупреждает.
    static func isOfficialHost(_ text: String) -> Bool {
        guard let host = URLComponents(string: text)?.host?.lowercased() else { return false }
        return host == "deyecloud.com" || host.hasSuffix(".deyecloud.com")
    }
}

// MARK: - Диагностика

struct DiagnosticsReport {
    struct Step: Identifiable {
        let id = UUID()
        let ok: Bool
        let title: String
        let detail: String?
    }

    var steps: [Step] = []
    var stationListJSON: String?
    var stationLatestJSON: String?
    var deviceLatestJSON: String?
    var snapshot: BatterySnapshot?

    mutating func add(_ ok: Bool, _ title: String, _ detail: String? = nil) {
        steps.append(Step(ok: ok, title: title, detail: detail))
    }

    /// Текст для копирования. Токена и ключей здесь нет; в сыром JSON могут быть название и адрес станции.
    var plainText: String {
        var lines: [String] = []
        for step in steps {
            lines.append("\(step.ok ? "OK " : "ERR") \(step.title)")
            if let detail = step.detail { lines.append("    " + detail.replacingOccurrences(of: "\n", with: "\n    ")) }
        }
        if let stationLatestJSON { lines.append("\n--- station/latest ---\n\(stationLatestJSON)") }
        if let deviceLatestJSON { lines.append("\n--- device/latest ---\n\(deviceLatestJSON)") }
        if let stationListJSON { lines.append("\n--- station/list ---\n\(stationListJSON)") }
        return lines.joined(separator: "\n")
    }
}

// MARK: - Клиент

struct Parsed<T> {
    let value: T
    let raw: Data
}

final class DeyeCloudClient: Sendable {
    /// Пока действует блокировка после неудачного входа, повторно логиниться не пытаемся.
    static let authBackoff: TimeInterval = 60 * 60
    /// Токен моложе этого возраста повторно не обновляем: отказ тогда не из-за токена.
    static let minTokenAge: TimeInterval = 5 * 60
    /// Запас до истечения токена.
    static let tokenSafetyMargin: TimeInterval = 10 * 60

    private let secrets: SecretStore
    private let shared: SharedStore
    private let transport: HTTPTransport
    private let now: @Sendable () -> Date

    init(
        secrets: SecretStore,
        shared: SharedStore,
        transport: HTTPTransport = URLSessionTransport(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.secrets = secrets
        self.shared = shared
        self.transport = transport
        self.now = now
    }

    // MARK: Публичный API

    /// Один запрос данных на обновление: токен, станция и серийный номер инвертора берутся из кэша.
    func fetchSnapshot() async throws -> BatterySnapshot {
        try await withToken { credentials, token in
            let station = try await self.resolveStation(credentials, token: token, preloaded: nil)
            // Основной источник — один ответ инвертора: заряд, мощности и время измерения с одного момента.
            // Станция обновляется с другой задержкой, и смесь двух источников даёт цифры, которые не сходятся.
            if let reading = try await self.inverterReading(credentials, token: token, stationId: station.id),
               let snapshot = reading.snapshot(
                   stationName: station.name,
                   fetchedAt: self.now(),
                   invertBatterySign: self.shared.invertBatterySign
               ) {
                return snapshot
            }
            return try await self.loadStationSnapshot(credentials, token: token, station: station)
        }
    }

    /// Пошаговая проверка для экрана диагностики. Принудительно логинится заново.
    func diagnose() async -> DiagnosticsReport {
        var report = DiagnosticsReport()
        guard let credentials = secrets.loadCredentials() else {
            report.add(false, "Ключи не заданы", "Откройте Настройки и введите AppID, AppSecret, логин и пароль.")
            return report
        }
        if !BaseURL.isOfficialHost(credentials.baseURL) {
            report.add(false, "Хост не из deyecloud.com", "Ключи и хэш пароля уходят на этот адрес. Убедитесь, что доверяете ему.")
        }
        do {
            shared.clearAuthFailure()
            secrets.deleteToken()
            let token = try await validToken(credentials, forceRefresh: true)
            if let stored = secrets.loadToken() {
                report.add(true, "Вход выполнен, токен получен", "Действует до \(Self.dateText(stored.expiresAt))")
            } else {
                report.add(false, "Токен получен, но не сохранился в Keychain", "Виджет будет входить заново при каждом обновлении. Проверьте подпись приложения и Keychain Sharing.")
            }

            let list = try await listStations(credentials, token: token)
            report.stationListJSON = Self.prettyJSON(list.raw)
            let stations = list.value.stations
            report.add(
                !stations.isEmpty,
                "Станций в аккаунте: \(stations.count)",
                stations.map { "\($0.id) · \($0.name ?? "без названия")" }.joined(separator: "\n")
            )
            guard !stations.isEmpty else { return report }

            let station = try await resolveStation(credentials, token: token, preloaded: stations)
            report.add(true, "Станция: \(station.name ?? "без названия") (\(station.id))")

            let latest = try await stationLatest(credentials, token: token, stationId: station.id)
            report.stationLatestJSON = Self.prettyJSON(latest.raw)
            let v = latest.value
            report.add(true, "station/latest получен", [
                "batterySOC=\(Self.number(v.batterySOC))",
                "batteryPower=\(Self.number(v.batteryPower))",
                "chargePower=\(Self.number(v.chargePower))",
                "dischargePower=\(Self.number(v.dischargePower))",
                "consumptionPower=\(Self.number(v.consumptionPower))",
                "generationPower=\(Self.number(v.generationPower))",
                "gridPower=\(Self.number(v.gridPower))",
                "lastUpdateTime=\(v.lastUpdateTime.map(Self.dateText) ?? "—")"
            ].joined(separator: "\n"))

            // Инвертор — основной источник цифр: всё берём из одного его ответа.
            var inverterSnapshot: BatterySnapshot?
            do {
                if let sn = try await inverterSN(credentials, token: token, stationId: station.id) {
                    let parsed = try await post(RawEnvelope.self, credentials: credentials, path: "device/latest", token: token, body: ["deviceList": [sn]])
                    try Self.ensureSuccess(parsed.value.success, parsed.value.code, parsed.value.msg)
                    report.deviceLatestJSON = Self.prettyJSON(parsed.raw)
                    if let reading = DeviceLatestReading(data: parsed.raw) {
                        report.add(true, "device/latest получен", reading.summary)
                        inverterSnapshot = reading.snapshot(stationName: station.name, fetchedAt: now(), invertBatterySign: shared.invertBatterySign)
                        if inverterSnapshot == nil {
                            report.add(false, "В показаниях инвертора нет SOC, BatteryPower или UPSLoadPower", "Цифры берутся из station/latest.")
                        }
                    } else {
                        report.add(false, "device/latest: нет показаний", "Облако отдало пустой список. Цифры берутся из station/latest.")
                    }
                } else {
                    report.add(false, "Инвертор не найден среди устройств станции", "Цифры берутся из station/latest.")
                }
            } catch {
                report.add(false, "device/latest недоступен", Self.message(for: error) + " Цифры берутся из station/latest.")
            }

            let item = stations.first { $0.id == station.id }
            let stationSnapshot = v.snapshot(
                stationName: station.name,
                fetchedAt: now(),
                invertBatterySign: shared.invertBatterySign,
                socFallback: item?.batterySOC,
                updatedFallback: item?.lastUpdateTime
            )
            if let snapshot = inverterSnapshot ?? stationSnapshot {
                report.snapshot = snapshot
                let source = inverterSnapshot != nil ? "инвертор" : "станция (запасной источник)"
                report.add(true, "Снимок собран", "Источник: \(source)\nЗаряд \(Fmt.percentValue(snapshot.socPercent))%, батарея: \(snapshot.direction.title) \(Fmt.powerOrDash(snapshot.batteryNetW.map { abs($0) }))")
            } else {
                report.add(false, "В ответе нет заряда батареи (SOC)", "Скопируйте отчёт целиком — по сырому ответу поправим сопоставление полей.")
            }
        } catch {
            report.add(false, "Ошибка", Self.message(for: error))
        }
        return report
    }

    // MARK: Инвертор (только чтение)

    /// Конверт ответа: успех, код и сообщение. Остальное разбирают отдельно по сырым байтам.
    private struct RawEnvelope: Decodable {
        var success: Bool
        var code: String?
        var msg: String?

        private enum Keys: String, CodingKey { case success, code, msg }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: Keys.self)
            code = container.flexibleString(.code)
            msg = container.flexibleString(.msg)
            success = container.flexibleBool(.success) ?? (code == nil || code == "1000000")
        }
    }

    /// Показания инвертора (device/latest). nil — инвертора нет среди устройств станции, облако не отдало
    /// показаний или это не наша ошибка: тогда цифры берём из станции. Ошибки токена и сети пробрасываем:
    /// первую исправит новый вход, на вторую станция тоже не ответит (и мы не ждём таймаут дважды).
    private func inverterReading(_ credentials: DeyeCredentials, token: String, stationId: Int64) async throws -> DeviceLatestReading? {
        do {
            guard let sn = try await inverterSN(credentials, token: token, stationId: stationId) else { return nil }
            let parsed = try await post(RawEnvelope.self, credentials: credentials, path: "device/latest", token: token,
                                        body: ["deviceList": [sn]])
            try Self.ensureSuccess(parsed.value.success, parsed.value.code, parsed.value.msg)
            return DeviceLatestReading(data: parsed.raw)
        } catch let error as DeyeError {
            if error.looksLikeAuthFailure { throw error }
            if case .network = error { throw error }
            return nil
        }
    }

    /// Серийный номер инвертора (не логгера). Запоминаем, чтобы не запрашивать список устройств каждый раз.
    private func inverterSN(_ credentials: DeyeCredentials, token: String, stationId: Int64) async throws -> String? {
        if let sn = shared.inverterSN { return sn }
        let devices = try await post(RawEnvelope.self, credentials: credentials, path: "station/device", token: token,
                                     body: ["stationIds": [stationId], "page": 1, "size": 50])
        try Self.ensureSuccess(devices.value.success, devices.value.code, devices.value.msg)
        guard let root = try? JSONSerialization.jsonObject(with: devices.raw) as? [String: Any],
              let items = root["deviceListItems"] as? [[String: Any]],
              let sn = items.first(where: { ($0["deviceType"] as? String) == "INVERTER" })?["deviceSn"] as? String else { return nil }
        shared.inverterSN = sn
        return sn
    }

    // MARK: Токен

    private func withToken<T>(_ body: (DeyeCredentials, String) async throws -> T) async throws -> T {
        guard let credentials = secrets.loadCredentials() else { throw DeyeError.notConfigured }
        let token = try await validToken(credentials, forceRefresh: false)
        do {
            return try await body(credentials, token)
        } catch let error as DeyeError where error.looksLikeAuthFailure {
            // Токен мог истечь раньше срока или быть отозван. Берём новый, но не чаще раза в 5 минут.
            if let stored = secrets.loadToken(), now().timeIntervalSince(stored.issuedAt) < Self.minTokenAge {
                throw error
            }
            secrets.deleteToken()
            let fresh = try await validToken(credentials, forceRefresh: true)
            return try await body(credentials, fresh)
        }
    }

    private func validToken(_ credentials: DeyeCredentials, forceRefresh: Bool) async throws -> String {
        let current = now()
        if !forceRefresh, let stored = secrets.loadToken(),
           stored.expiresAt > current.addingTimeInterval(Self.tokenSafetyMargin) {
            return stored.accessToken
        }
        if !forceRefresh, let failure = shared.authFailure, failure.fingerprint == credentials.fingerprint {
            let elapsed = current.timeIntervalSince(failure.at)
            if elapsed >= 0, elapsed < Self.authBackoff {
                let minutes = max(1, Int(((Self.authBackoff - elapsed) / 60).rounded(.up)))
                throw DeyeError.authBlocked(message: failure.message, retryInMinutes: minutes)
            }
        }

        let parsed: Parsed<TokenResponse>
        do {
            parsed = try await post(
                TokenResponse.self,
                credentials: credentials,
                path: "account/token",
                token: nil,
                query: [URLQueryItem(name: "appId", value: credentials.appId)],
                body: Self.tokenBody(credentials)
            )
        } catch DeyeError.http(let status) where (400..<500).contains(status) {
            // 4xx на входе — почти наверняка неверные ключи или логин. 5xx и сетевые ошибки блокировку не включают.
            recordAuthFailure(credentials, message: "HTTP \(status)")
            throw DeyeError.http(status)
        }

        let response = parsed.value
        guard response.success, let rawToken = response.accessToken, !rawToken.isEmpty else {
            recordAuthFailure(credentials, message: response.msg ?? "ошибка входа")
            throw DeyeError.api(code: response.code, message: response.msg)
        }
        let token = Self.stripBearer(rawToken)
        let lifetime = response.expiresInSeconds ?? 30 * 24 * 3600
        try? secrets.saveToken(StoredToken(accessToken: token, issuedAt: current, expiresAt: current.addingTimeInterval(lifetime)))
        shared.clearAuthFailure()
        return token
    }

    private func recordAuthFailure(_ credentials: DeyeCredentials, message: String) {
        shared.authFailure = AuthFailure(at: now(), fingerprint: credentials.fingerprint, message: message)
    }

    // MARK: Данные

    private struct StationRef {
        let id: Int64
        let name: String?
    }

    /// Запасной путь: цифры станции целиком (инвертор недоступен или не отдаёт нужных ключей).
    private func loadStationSnapshot(_ credentials: DeyeCredentials, token: String, station: StationRef) async throws -> BatterySnapshot {
        let latest = try await stationLatest(credentials, token: token, stationId: station.id)
        let invert = shared.invertBatterySign
        if let snapshot = latest.value.snapshot(stationName: station.name, fetchedAt: now(), invertBatterySign: invert) {
            return snapshot
        }
        // В station/latest нет SOC — пробуем взять его из списка станций.
        let list = try await listStations(credentials, token: token)
        let item = list.value.stations.first { $0.id == station.id }
        if let snapshot = latest.value.snapshot(
            stationName: station.name,
            fetchedAt: now(),
            invertBatterySign: invert,
            socFallback: item?.batterySOC,
            updatedFallback: item?.lastUpdateTime
        ) {
            return snapshot
        }
        throw DeyeError.noBatteryData
    }

    private func resolveStation(
        _ credentials: DeyeCredentials,
        token: String,
        preloaded: [StationListResponse.Station]?
    ) async throws -> StationRef {
        if let id = shared.stationId { return StationRef(id: id, name: shared.stationName) }
        let stations: [StationListResponse.Station]
        if let preloaded {
            stations = preloaded
        } else {
            stations = try await listStations(credentials, token: token).value.stations
        }
        guard let chosen = stations.first(where: { $0.batterySOC != nil }) ?? stations.first else {
            throw DeyeError.noStations
        }
        shared.stationId = chosen.id
        shared.stationName = chosen.name
        return StationRef(id: chosen.id, name: chosen.name)
    }

    private func listStations(_ credentials: DeyeCredentials, token: String) async throws -> Parsed<StationListResponse> {
        let parsed = try await post(
            StationListResponse.self,
            credentials: credentials,
            path: "station/list",
            token: token,
            body: ["page": 1, "size": 50]
        )
        try Self.ensureSuccess(parsed.value.success, parsed.value.code, parsed.value.msg)
        return parsed
    }

    private func stationLatest(_ credentials: DeyeCredentials, token: String, stationId: Int64) async throws -> Parsed<StationLatestResponse> {
        let parsed = try await post(
            StationLatestResponse.self,
            credentials: credentials,
            path: "station/latest",
            token: token,
            body: ["stationId": stationId]
        )
        try Self.ensureSuccess(parsed.value.success, parsed.value.code, parsed.value.msg)
        return parsed
    }

    // MARK: HTTP

    private func post<T: Decodable>(
        _ type: T.Type,
        credentials: DeyeCredentials,
        path: String,
        token: String?,
        query: [URLQueryItem] = [],
        body: [String: Any]
    ) async throws -> Parsed<T> {
        let request = try makeRequest(credentials, path: path, token: token, query: query, body: body)
        let result: (Data, Int)
        do {
            result = try await transport.send(request)
        } catch let error as DeyeError {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw DeyeError.network(Self.describe(error))
        }
        let (data, status) = result
        guard (200..<300).contains(status) else { throw DeyeError.http(status) }
        do {
            return Parsed(value: try JSONDecoder().decode(T.self, from: data), raw: data)
        } catch {
            throw DeyeError.badResponse
        }
    }

    private func makeRequest(
        _ credentials: DeyeCredentials,
        path: String,
        token: String?,
        query: [URLQueryItem],
        body: [String: Any]
    ) throws -> URLRequest {
        guard let base = BaseURL.normalize(credentials.baseURL),
              var components = URLComponents(string: base + "/" + path) else { throw DeyeError.invalidBaseURL }
        components.queryItems = query.isEmpty ? nil : query
        guard let url = components.url else { throw DeyeError.invalidBaseURL }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 12
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
        return request
    }

    // MARK: Помощники

    static func tokenBody(_ credentials: DeyeCredentials) -> [String: Any] {
        // Без companyId: токен личного пользователя. Пароль — SHA-256.
        var body: [String: Any] = ["appSecret": credentials.appSecret, "password": credentials.passwordSHA256]
        switch credentials.loginKind {
        case .email:
            body["email"] = credentials.login
        case .username:
            body["username"] = credentials.login
        case .mobile:
            body["mobile"] = credentials.login
            body["countryCode"] = credentials.countryCode
        }
        return body
    }

    /// Токен может прийти с префиксом «Bearer » или без. Храним без префикса.
    static func stripBearer(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.lowercased().hasPrefix("bearer ") {
            return String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    private static func ensureSuccess(_ success: Bool, _ code: String?, _ message: String?) throws {
        if !success { throw DeyeError.api(code: code, message: message) }
    }

    /// Описание сетевой ошибки без URL и тел запросов.
    private static func describe(_ error: Error) -> String {
        guard let urlError = error as? URLError else { return "сетевая ошибка" }
        switch urlError.code {
        case .notConnectedToInternet, .dataNotAllowed: return "нет интернета"
        case .timedOut: return "превышено время ожидания"
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed: return "сервер недоступен"
        case .secureConnectionFailed, .serverCertificateUntrusted: return "ошибка защищённого соединения"
        default: return "сетевая ошибка \(urlError.code.rawValue)"
        }
    }

    static func message(for error: Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? "Неизвестная ошибка"
    }

    static func prettyJSON(_ data: Data) -> String {
        guard let object = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]),
              let text = String(data: pretty, encoding: .utf8) else {
            return String(data: data, encoding: .utf8) ?? "<не текст>"
        }
        return text
    }

    private static func number(_ value: Double?) -> String {
        guard let value else { return "—" }
        return String(format: "%g", value)
    }

    private static func dateText(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}
