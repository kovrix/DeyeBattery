import Foundation
import XCTest

/// Точка отсчёта для тестов: «время данных».
let t0: Date = ISO8601DateFormatter().date(from: "2026-11-09T10:00:00Z")!

// MARK: - Хранилище секретов в памяти

final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var credentials: DeyeCredentials?
    private var token: StoredToken?

    init(credentials: DeyeCredentials? = nil, token: StoredToken? = nil) {
        self.credentials = credentials
        self.token = token
    }

    func loadCredentials() -> DeyeCredentials? { locked { credentials } }
    func saveCredentials(_ credentials: DeyeCredentials) throws { locked { self.credentials = credentials } }
    func deleteCredentials() { locked { credentials = nil } }
    func loadToken() -> StoredToken? { locked { token } }
    func saveToken(_ token: StoredToken) throws { locked { self.token = token } }
    func deleteToken() { locked { token = nil } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }
}

// MARK: - Подменный транспорт

final class MockTransport: HTTPTransport, @unchecked Sendable {
    typealias Handler = (URLRequest) throws -> (Data, Int)

    private let lock = NSLock()
    private var recorded: [URLRequest] = []
    private let handler: Handler

    init(_ handler: @escaping Handler) {
        self.handler = handler
    }

    var requests: [URLRequest] {
        lock.withLock { recorded }
    }

    var paths: [String] { requests.map { $0.url?.path ?? "" } }
    /// Поток токена и станции без запросов к инвертору.
    var corePaths: [String] { paths.filter { !$0.hasSuffix("/station/device") && !$0.hasSuffix("/device/latest") } }

    func send(_ request: URLRequest) async throws -> (Data, Int) {
        lock.withLock { recorded.append(request) }
        return try handler(request)
    }
}

// MARK: - Фикстуры (синтетические, по схеме Swagger DeyeCloud; реальных ответов у нас нет)

extension DeyeCredentials {
    static let sample = DeyeCredentials(
        appId: "APPID",
        appSecret: "SECRET",
        login: "user@example.com",
        passwordSHA256: "hunter2".sha256Hex
    )
}

enum Fixture {
    static let tokenOK = #"{"code":"1000000","msg":"success","success":true,"requestId":"r1","accessToken":"abc.def.ghi","tokenType":"bearer","refreshToken":"rrr","expiresIn":"5183999","scope":null,"uid":42}"#
    static let tokenWithPrefix = #"{"success":true,"accessToken":"Bearer abc.def.ghi","expiresIn":5183999}"#
    static let tokenRejected = #"{"code":"2101016","msg":"account or password error","success":false,"requestId":"r1"}"#
    static let tokenInvalidFailure = #"{"code":"2101019","msg":"token invalid or expired","success":false,"requestId":"x"}"#

    static var stations: String {
        #"{"code":"1000000","msg":"success","success":true,"requestId":"r2","total":1,"stationList":[{"id":1234567,"name":"Home","batterySOC":76.0,"generationPower":180.0,"lastUpdateTime":\#(Int(t0.timeIntervalSince1970)),"connectionStatus":"NORMAL"}]}"#
    }

    static let stationDevices = #"{"success":true,"total":2,"deviceListItems":[{"deviceSn":"LOGGER1","deviceType":"COLLECTOR","connectStatus":1},{"deviceSn":"SN123","deviceType":"INVERTER","connectStatus":1}]}"#

    /// Ответ device/latest: все значения с одного момента. Знак BatteryPower как у инвертора: минус — заряд.
    /// Время измерения на минуту новее, чем у станции (так бывает и в жизни).
    static func device(
        soc: Double,
        batteryPower: Double,
        load: Double,
        grid: Double,
        pv: Double = 0,
        collected: Date = t0.addingTimeInterval(60)
    ) -> String {
        func item(_ key: String, _ value: Double, _ unit: String) -> String {
            #"{"key":"\#(key)","value":"\#(value)","unit":"\#(unit)"}"#
        }
        let items = [
            item("SOC", soc, "%"),
            item("BatteryPower", batteryPower, "W"),
            item("UPSLoadPower", load, "W"),
            item("TotalGridPower", grid, "W"),
            item("TotalDCInputPower", pv, "W"),
            item("TotalConsumptionPower", load * 2 + 100, "W") // у инвертора это число задваивается, мы его не берём
        ].joined(separator: ",")
        return #"{"success":true,"deviceDataList":[{"deviceSn":"SN123","deviceState":1,"collectionTime":\#(Int(collected.timeIntervalSince1970)),"dataList":[\#(items)]}]}"#
    }

    /// Свет пропал, дом на батарее: разряд 1450 Вт, нагрузка резерва 1520 Вт, панели дают 180 Вт.
    static let deviceDischarging = device(soc: 76, batteryPower: 1450, load: 1520, grid: 0, pv: 180)
    /// Инвертор без заряда и мощности батареи (другая модель): смешивать со станцией нельзя.
    static let deviceWithoutBattery = #"{"success":true,"deviceDataList":[{"deviceSn":"SN123","collectionTime":1794236573,"dataList":[{"key":"UPSLoadPower","value":"1884","unit":"W"},{"key":"TotalGridPower","value":"2900","unit":"W"}]}]}"#
    /// У устройства нет свежих данных: облако отдаёт пустой список, а не ошибку.
    static let deviceEmpty = #"{"success":true,"deviceDataList":[]}"#

    static let stationsWithoutSOC = #"{"success":true,"stationList":[{"id":1,"name":"Home"}]}"#

    static let latestDischarging = #"{"code":"1000000","msg":"success","success":true,"requestId":"r3","generationPower":180.0,"gridPower":0.0,"consumptionPower":1520.0,"purchasePower":0.0,"wirePower":0.0,"chargePower":0.0,"dischargePower":1450.0,"batteryPower":1450.0,"batterySOC":76.0,"lastUpdateTime":"2026-11-09T10:00:00Z"}"#
    static let latestCharging = #"{"success":true,"generationPower":3100,"consumptionPower":600,"chargePower":2300,"dischargePower":0,"batteryPower":-2300,"batterySOC":45,"lastUpdateTime":"2026-11-09T10:00:00Z"}"#
    /// Станция отстаёт от инвертора: видит заряд 99% и 500 Вт, а инвертор уже 100% и 106 Вт.
    static var latestStaleCharging: String {
        #"{"success":true,"batterySOC":99,"chargePower":500,"dischargePower":0,"batteryPower":-500,"consumptionPower":364,"generationPower":0,"lastUpdateTime":\#(Int(t0.timeIntervalSince1970))}"#
    }
    static let latestBatteryPowerOnly = #"{"success":true,"batteryPower":500,"batterySOC":50}"#
    static let latestWithoutSOC = #"{"success":true,"consumptionPower":400,"dischargePower":400,"chargePower":0}"#

    static var latestStrings: String {
        #"{"success":"true","batterySOC":"64.5","dischargePower":"300","chargePower":"0","consumptionPower":"310","lastUpdateTime":"\#(Int(t0.timeIntervalSince1970))"}"#
    }
}

/// Простой маршрутизатор: по хвосту пути отдаёт заранее заданные ответы.
/// `device: nil` — инвертор недоступен (HTTP 500), цифры берутся из станции.
func router(
    token: String = Fixture.tokenOK,
    stations: String = Fixture.stations,
    latest: String = Fixture.latestDischarging,
    device: String? = Fixture.deviceDischarging
) -> MockTransport.Handler {
    { request in
        let path = request.url?.path ?? ""
        if path.hasSuffix("/account/token") { return (Data(token.utf8), 200) }
        if path.hasSuffix("/station/list") { return (Data(stations.utf8), 200) }
        if path.hasSuffix("/station/latest") { return (Data(latest.utf8), 200) }
        if path.hasSuffix("/station/device") { return (Data(Fixture.stationDevices.utf8), 200) }
        if path.hasSuffix("/device/latest") {
            guard let device else { return (Data("oops".utf8), 500) }
            return (Data(device.utf8), 200)
        }
        return (Data("{}".utf8), 404)
    }
}

struct Harness {
    let client: DeyeCloudClient
    let secrets: InMemorySecretStore
    let shared: SharedStore
    let transport: MockTransport
    let now: Date
}

func makeHarness(
    credentials: DeyeCredentials? = .sample,
    token: StoredToken? = nil,
    now: Date = t0.addingTimeInterval(120),
    handler: @escaping MockTransport.Handler
) -> Harness {
    let suite = "test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    defaults.removePersistentDomain(forName: suite)
    let secrets = InMemorySecretStore(credentials: credentials, token: token)
    let shared = SharedStore(defaults: defaults)
    let transport = MockTransport(handler)
    let client = DeyeCloudClient(secrets: secrets, shared: shared, transport: transport, now: { now })
    return Harness(client: client, secrets: secrets, shared: shared, transport: transport, now: now)
}

func jsonBody(_ request: URLRequest, file: StaticString = #filePath, line: UInt = #line) -> [String: Any] {
    guard let data = request.httpBody,
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
        XCTFail("У запроса нет JSON-тела", file: file, line: line)
        return [:]
    }
    return object
}

func assertThrows<E: Error & Equatable>(
    _ expected: E,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ body: () async throws -> Void
) async {
    do {
        try await body()
        XCTFail("Ожидали ошибку \(expected)", file: file, line: line)
    } catch let error as E {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("Другая ошибка: \(error)", file: file, line: line)
    }
}
