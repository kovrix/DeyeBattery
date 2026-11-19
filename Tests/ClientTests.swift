import XCTest

final class DeyeCloudClientTests: XCTestCase {

    // MARK: Вход

    func testSHA256KnownVectors() {
        XCTAssertEqual("abc".sha256Hex, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual("".sha256Hex, "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testTokenRequestShape() async throws {
        let h = makeHarness(handler: router())
        _ = try await h.client.fetchSnapshot()

        let first = try XCTUnwrap(h.transport.requests.first)
        XCTAssertEqual(first.url?.absoluteString, "https://eu1-developer.deyecloud.com/v1.0/account/token?appId=APPID")
        XCTAssertEqual(first.httpMethod, "POST")
        XCTAssertEqual(first.value(forHTTPHeaderField: "Content-Type"), "application/json")
        XCTAssertNil(first.value(forHTTPHeaderField: "Authorization"))

        let body = jsonBody(first)
        XCTAssertEqual(Set(body.keys), ["appSecret", "email", "password"], "companyId не отправляем")
        XCTAssertEqual(body["appSecret"] as? String, "SECRET")
        XCTAssertEqual(body["email"] as? String, "user@example.com")
        XCTAssertEqual(body["password"] as? String, "hunter2".sha256Hex)
    }

    func testMobileLoginBody() async throws {
        var credentials = DeyeCredentials.sample
        credentials.loginKind = .mobile
        credentials.login = "501234567"
        credentials.countryCode = "380"
        let h = makeHarness(credentials: credentials, handler: router())
        _ = try await h.client.fetchSnapshot()

        let body = jsonBody(try XCTUnwrap(h.transport.requests.first))
        XCTAssertEqual(Set(body.keys), ["appSecret", "mobile", "countryCode", "password"])
        XCTAssertEqual(body["mobile"] as? String, "501234567")
        XCTAssertEqual(body["countryCode"] as? String, "380")
    }

    func testBearerPrefixIsNormalized() async throws {
        for token in [Fixture.tokenOK, Fixture.tokenWithPrefix] {
            let h = makeHarness(handler: router(token: token))
            _ = try await h.client.fetchSnapshot()
            let listRequest = h.transport.requests[1]
            XCTAssertEqual(listRequest.value(forHTTPHeaderField: "Authorization"), "Bearer abc.def.ghi")
        }
    }

    // MARK: Данные

    func testFetchSnapshotComesFromInverterOnly() async throws {
        let h = makeHarness(handler: router())
        let snapshot = try await h.client.fetchSnapshot()

        XCTAssertEqual(
            h.transport.paths,
            ["/v1.0/account/token", "/v1.0/station/list", "/v1.0/station/device", "/v1.0/device/latest"],
            "станция за цифрами не ходит: все значения из одного ответа инвертора"
        )
        XCTAssertEqual(snapshot.socPercent, 76)
        XCTAssertEqual(snapshot.batteryNetW, -1450)
        XCTAssertEqual(snapshot.direction, .discharging)
        XCTAssertEqual(snapshot.loadW, 1520)
        XCTAssertEqual(snapshot.pvW, 180)
        XCTAssertEqual(snapshot.gridW, 0)
        XCTAssertEqual(snapshot.stationName, "Home")
        XCTAssertEqual(snapshot.sourceUpdatedAt, t0.addingTimeInterval(60), "время измерения с инвертора")
        XCTAssertEqual(snapshot.fetchedAt, h.now)
        XCTAssertEqual(h.shared.stationId, 1234567)
        XCTAssertEqual(h.shared.stationName, "Home")
        let request = try XCTUnwrap(h.transport.requests.last)
        XCTAssertEqual(jsonBody(request)["deviceList"] as? [String], ["SN123"])
    }

    func testSecondFetchReusesTokenStationAndInverter() async throws {
        let h = makeHarness(handler: router())
        _ = try await h.client.fetchSnapshot()
        _ = try await h.client.fetchSnapshot()

        XCTAssertEqual(h.transport.paths.count, 5, "второй раз — только device/latest")
        XCTAssertEqual(h.transport.paths.last, "/v1.0/device/latest")
        XCTAssertEqual(h.shared.inverterSN, "SN123", "берём инвертор, а не логгер")
        XCTAssertEqual(h.transport.paths.filter { $0.hasSuffix("/station/device") }.count, 1)
        XCTAssertFalse(h.transport.paths.contains { $0.hasSuffix("/station/latest") })
    }

    func testSnapshotIsConsistentWhenStationLagsBehindInverter() async throws {
        // Реальный случай: станция ещё видит заряд 500 Вт при 99%, а инвертор уже 106 Вт при 100%.
        // Раньше цифры склеивались из двух источников, и заряд получался больше потребления из сети.
        let device = Fixture.device(soc: 100, batteryPower: -106, load: 261, grid: 364)
        let h = makeHarness(handler: router(latest: Fixture.latestStaleCharging, device: device))
        let snapshot = try await h.client.fetchSnapshot()

        XCTAssertEqual(snapshot.socPercent, 100)
        XCTAssertEqual(snapshot.batteryNetW, 106)
        XCTAssertEqual(snapshot.direction, .charging)
        XCTAssertEqual(snapshot.loadW, 261)
        XCTAssertEqual(snapshot.gridW, 364)
        XCTAssertEqual(snapshot.totalDrawW, 364)
        // Дом и заряд вместе не больше мощности из сети (плюс потери инвертора).
        let consumed = try XCTUnwrap(snapshot.loadW) + XCTUnwrap(snapshot.batteryNetW)
        XCTAssertLessThanOrEqual(consumed, try XCTUnwrap(snapshot.gridW) + 15)
    }

    func testStationIsTheFallbackWhenInverterIsUnavailable() async throws {
        let h = makeHarness(handler: router(device: nil))
        let snapshot = try await h.client.fetchSnapshot()

        XCTAssertEqual(snapshot.socPercent, 76)
        XCTAssertEqual(snapshot.batteryNetW, -1450)
        XCTAssertEqual(snapshot.loadW, 1520, "значения станции целиком")
        XCTAssertEqual(snapshot.sourceUpdatedAt, t0, "время станции")
        XCTAssertEqual(h.transport.paths.last, "/v1.0/station/latest")
    }

    func testInverterWithoutBatteryKeysFallsBackToStationInsteadOfMixing() async throws {
        for device in [Fixture.deviceWithoutBattery, Fixture.deviceEmpty] {
            let h = makeHarness(handler: router(device: device))
            let snapshot = try await h.client.fetchSnapshot()
            XCTAssertEqual(snapshot.socPercent, 76)
            XCTAssertEqual(snapshot.loadW, 1520, "нагрузка станции целиком, без примеси UPSLoadPower инвертора")
            XCTAssertEqual(snapshot.gridW, 0, "сеть станции, а не 2900 инвертора")
            XCTAssertEqual(snapshot.sourceUpdatedAt, t0)
        }
    }

    func testRejectedTokenOnInverterRequestIsRefreshedOnce() async throws {
        let old = StoredToken(accessToken: "old", issuedAt: t0.addingTimeInterval(-3600), expiresAt: t0.addingTimeInterval(86_400 * 30))
        var latestCalls = 0
        let h = makeHarness(token: old) { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/account/token") { return (Data(Fixture.tokenOK.utf8), 200) }
            if path.hasSuffix("/device/latest") {
                latestCalls += 1
                let body = latestCalls == 1 ? Fixture.tokenInvalidFailure : Fixture.deviceDischarging
                return (Data(body.utf8), 200)
            }
            return (Data("{}".utf8), 404)
        }
        h.shared.stationId = 1234567
        h.shared.inverterSN = "SN123"

        let snapshot = try await h.client.fetchSnapshot()
        XCTAssertEqual(snapshot.socPercent, 76)
        XCTAssertEqual(h.transport.paths, ["/v1.0/device/latest", "/v1.0/account/token", "/v1.0/device/latest"])
        XCTAssertEqual(h.transport.requests[0].value(forHTTPHeaderField: "Authorization"), "Bearer old")
        XCTAssertEqual(h.transport.requests[2].value(forHTTPHeaderField: "Authorization"), "Bearer abc.def.ghi")
    }

    func testNetworkErrorOnInverterIsNotRetriedAgainstStation() async {
        let fresh = StoredToken(accessToken: "fresh", issuedAt: t0, expiresAt: t0.addingTimeInterval(86_400))
        let h = makeHarness(token: fresh) { _ in throw URLError(.notConnectedToInternet) }
        h.shared.stationId = 1
        h.shared.inverterSN = "SN123"

        await assertThrows(DeyeError.network("нет интернета")) { _ = try await h.client.fetchSnapshot() }
        XCTAssertEqual(h.transport.paths, ["/v1.0/device/latest"], "станцию не дёргаем: она тоже не ответит")
    }

    func testDeviceReadingMapsKeysAndSigns() {
        let base = ["SOC": "50", "UPSLoadPower": "300"]
        func net(_ battery: String, invert: Bool = false) -> Double? {
            DeviceLatestReading(values: base.merging(["BatteryPower": battery]) { $1 }).netBatteryPower(invert: invert)
        }
        XCTAssertEqual(net("-969"), 969, "у инвертора минус — заряд")
        XCTAssertEqual(net("1450"), -1450)
        XCTAssertEqual(net("0"), 0)
        XCTAssertEqual(net("-100", invert: true), -100)
        XCTAssertNil(DeviceLatestReading(values: base).netBatteryPower(invert: false))

        XCTAssertEqual(DeviceLatestReading(values: ["BMSSOC": "88"]).soc, 88, "запасной ключ")
        XCTAssertEqual(DeviceLatestReading(values: ["SOC": "97", "BMSSOC": "88"]).soc, 97)
        XCTAssertEqual(DeviceLatestReading(values: ["DCPowerPV1": "100", "DCPowerPV2": "50.5"]).pvW, 150.5)
        XCTAssertEqual(DeviceLatestReading(values: ["TotalDCInputPower": "10", "DCPowerPV1": "100"]).pvW, 10)
        XCTAssertNil(DeviceLatestReading(values: [:]).pvW)
    }

    func testDeviceReadingParsesResponseShapes() throws {
        let numeric = #"{"success":true,"deviceDataList":[{"collectionTime":1794236573000,"dataList":[{"key":"SOC","value":97,"unit":"%"},{"key":"BatteryPower","value":"-969.5"}]}]}"#
        let reading = try XCTUnwrap(DeviceLatestReading(data: Data(numeric.utf8)))
        XCTAssertEqual(reading.soc, 97, "число вместо строки тоже разбираем")
        XCTAssertEqual(reading.number("BatteryPower"), -969.5)
        XCTAssertEqual(reading.collectedAt, Date(timeIntervalSince1970: 1_794_236_573), "миллисекунды понимаем")

        XCTAssertNil(DeviceLatestReading(data: Data(Fixture.deviceEmpty.utf8)), "пустой список — не данные")
        XCTAssertNil(DeviceLatestReading(data: Data("oops".utf8)))
    }

    func testChargingFromExplicitFields() async throws {
        let h = makeHarness(handler: router(latest: Fixture.latestCharging, device: nil))
        let snapshot = try await h.client.fetchSnapshot()
        XCTAssertEqual(snapshot.socPercent, 45)
        XCTAssertEqual(snapshot.batteryNetW, 2300)
        XCTAssertEqual(snapshot.direction, .charging)
        XCTAssertEqual(snapshot.pvW, 3100)
    }

    func testBatteryPowerOnlyAndInversion() async throws {
        let h = makeHarness(handler: router(latest: Fixture.latestBatteryPowerOnly, device: nil))

        var snapshot = try await h.client.fetchSnapshot()
        XCTAssertEqual(snapshot.batteryNetW, -500, "допущение: положительное batteryPower — разряд")
        XCTAssertEqual(snapshot.direction, .discharging)

        h.shared.invertBatterySign = true
        snapshot = try await h.client.fetchSnapshot()
        XCTAssertEqual(snapshot.batteryNetW, 500)
        XCTAssertEqual(snapshot.direction, .charging)
    }

    func testNumbersAsStrings() async throws {
        let h = makeHarness(handler: router(latest: Fixture.latestStrings, device: nil))
        let snapshot = try await h.client.fetchSnapshot()
        XCTAssertEqual(snapshot.socPercent, 64.5)
        XCTAssertEqual(snapshot.batteryNetW, -300)
        XCTAssertEqual(snapshot.loadW, 310, "значения станции, пришедшие строками")
        XCTAssertEqual(snapshot.sourceUpdatedAt, t0)
    }

    func testSOCFallsBackToStationList() async throws {
        let h = makeHarness(handler: router(latest: Fixture.latestWithoutSOC, device: nil))
        let snapshot = try await h.client.fetchSnapshot()
        XCTAssertEqual(snapshot.socPercent, 76, "SOC взят из station/list")
        XCTAssertEqual(snapshot.batteryNetW, -400)
        XCTAssertEqual(
            h.transport.corePaths,
            ["/v1.0/account/token", "/v1.0/station/list", "/v1.0/station/latest", "/v1.0/station/list"]
        )
    }

    func testMissingSOCEverywhereThrows() async {
        let h = makeHarness(handler: router(stations: Fixture.stationsWithoutSOC, latest: Fixture.latestWithoutSOC, device: nil))
        await assertThrows(DeyeError.noBatteryData) { _ = try await h.client.fetchSnapshot() }
    }

    func testStationListSkipsBrokenItems() throws {
        let json = #"{"success":true,"stationList":[{"name":"no id"},{"id":"77","name":"ok"}]}"#
        let response = try JSONDecoder().decode(StationListResponse.self, from: Data(json.utf8))
        XCTAssertEqual(response.stations.map(\.id), [77])
    }

    func testNetBatteryPowerTable() throws {
        func net(_ json: String, invert: Bool = false) throws -> Double? {
            try JSONDecoder().decode(StationLatestResponse.self, from: Data(json.utf8)).netBatteryPower(invert: invert)
        }
        XCTAssertNil(try net("{}"))
        XCTAssertEqual(try net(#"{"chargePower":0,"dischargePower":0}"#), 0)
        XCTAssertEqual(try net(#"{"batteryPower":0}"#), 0)
        XCTAssertEqual(try net(#"{"batteryPower":-300}"#), 300)
        XCTAssertEqual(try net(#"{"chargePower":100,"dischargePower":0,"batteryPower":999}"#), 100, "явные поля важнее batteryPower")
        XCTAssertEqual(try net(#"{"chargePower":0,"dischargePower":0,"batteryPower":250}"#), -250)
        XCTAssertEqual(try net(#"{"chargePower":100,"dischargePower":0}"#, invert: true), -100)
    }

    // MARK: Токен: повторный вход и защита аккаунта

    func testRetriesOnceWhenTokenIsRejected() async throws {
        let old = StoredToken(accessToken: "old", issuedAt: t0.addingTimeInterval(-3600), expiresAt: t0.addingTimeInterval(86_400 * 30))
        var latestCalls = 0
        let h = makeHarness(token: old) { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/account/token") { return (Data(Fixture.tokenOK.utf8), 200) }
            if path.hasSuffix("/station/latest") {
                latestCalls += 1
                let body = latestCalls == 1 ? Fixture.tokenInvalidFailure : Fixture.latestDischarging
                return (Data(body.utf8), 200)
            }
            return (Data("{}".utf8), 404)
        }
        h.shared.stationId = 1234567

        let snapshot = try await h.client.fetchSnapshot()
        XCTAssertEqual(snapshot.socPercent, 76)
        XCTAssertEqual(h.transport.corePaths, ["/v1.0/station/latest", "/v1.0/account/token", "/v1.0/station/latest"])
        let core = h.transport.requests.filter { request in
            let path = request.url?.path ?? ""
            return !path.hasSuffix("/station/device") && !path.hasSuffix("/device/latest")
        }
        XCTAssertEqual(core[0].value(forHTTPHeaderField: "Authorization"), "Bearer old")
        XCTAssertEqual(core[2].value(forHTTPHeaderField: "Authorization"), "Bearer abc.def.ghi")
    }

    func testDoesNotRefreshAFreshToken() async {
        let fresh = StoredToken(accessToken: "fresh", issuedAt: t0.addingTimeInterval(60), expiresAt: t0.addingTimeInterval(86_400))
        let h = makeHarness(token: fresh, handler: router(latest: Fixture.tokenInvalidFailure, device: nil))
        h.shared.stationId = 1
        await assertThrows(DeyeError.api(code: "2101019", message: "token invalid or expired")) {
            _ = try await h.client.fetchSnapshot()
        }
        XCTAssertEqual(h.transport.corePaths, ["/v1.0/station/latest"], "токену меньше 5 минут — заново не логинимся")
    }

    func testAuthBackoffAvoidsRepeatedLogins() async throws {
        let h = makeHarness(handler: router(token: Fixture.tokenRejected))

        await assertThrows(DeyeError.api(code: "2101016", message: "account or password error")) {
            _ = try await h.client.fetchSnapshot()
        }
        XCTAssertEqual(h.transport.corePaths.count, 1)
        XCTAssertNotNil(h.shared.authFailure)

        do {
            _ = try await h.client.fetchSnapshot()
            XCTFail("Ожидали блокировку повторного входа")
        } catch let error as DeyeError {
            guard case .authBlocked = error else { return XCTFail("Другая ошибка: \(error)") }
        }
        XCTAssertEqual(h.transport.corePaths.count, 1, "в период блокировки сеть не трогаем")

        h.shared.clearAuthFailure() // так делает сохранение настроек
        _ = try? await h.client.fetchSnapshot()
        XCTAssertEqual(h.transport.corePaths.count, 2)
    }

    func testClientErrorOnLoginBlocksButServerErrorDoesNot() async {
        let rejected = makeHarness { _ in (Data("denied".utf8), 401) }
        await assertThrows(DeyeError.http(401)) { _ = try await rejected.client.fetchSnapshot() }
        XCTAssertNotNil(rejected.shared.authFailure)

        let broken = makeHarness { _ in (Data("oops".utf8), 500) }
        await assertThrows(DeyeError.http(500)) { _ = try await broken.client.fetchSnapshot() }
        await assertThrows(DeyeError.http(500)) { _ = try await broken.client.fetchSnapshot() }
        XCTAssertNil(broken.shared.authFailure)
        XCTAssertEqual(broken.transport.corePaths.count, 2, "5xx не блокирует повторы")
    }

    // MARK: Ошибки

    func testNotConfigured() async {
        let h = makeHarness(credentials: nil, handler: router())
        await assertThrows(DeyeError.notConfigured) { _ = try await h.client.fetchSnapshot() }
        XCTAssertTrue(h.transport.requests.isEmpty)
    }

    func testInsecureBaseURLNeverReachesNetwork() async {
        var credentials = DeyeCredentials.sample
        credentials.baseURL = "http://eu1-developer.deyecloud.com/v1.0"
        let h = makeHarness(credentials: credentials, handler: router())
        await assertThrows(DeyeError.invalidBaseURL) { _ = try await h.client.fetchSnapshot() }
        XCTAssertTrue(h.transport.requests.isEmpty)
    }

    func testNetworkErrorIsWrapped() async {
        let h = makeHarness { _ in throw URLError(.notConnectedToInternet) }
        await assertThrows(DeyeError.network("нет интернета")) { _ = try await h.client.fetchSnapshot() }
    }

    func testGarbageResponseIsBadResponse() async {
        let h = makeHarness { _ in (Data("<html>502</html>".utf8), 200) }
        await assertThrows(DeyeError.badResponse) { _ = try await h.client.fetchSnapshot() }
    }

    // MARK: Диагностика

    func testDiagnosticsHappyPathAndNoSecrets() async {
        let h = makeHarness(handler: router())
        let report = await h.client.diagnose()

        XCTAssertTrue(report.steps.allSatisfy { $0.ok }, report.plainText)
        XCTAssertEqual(report.snapshot?.socPercent, 76)
        XCTAssertEqual(report.snapshot?.sourceUpdatedAt, t0.addingTimeInterval(60), "цифры из инвертора")
        XCTAssertEqual(report.stationLatestJSON?.contains("batterySOC"), true)
        XCTAssertEqual(report.deviceLatestJSON?.contains("UPSLoadPower"), true)
        XCTAssertTrue(report.plainText.contains("--- device/latest ---"))
        XCTAssertEqual(report.steps.last?.detail?.contains("Источник: инвертор"), true, report.plainText)
        for secret in ["abc.def.ghi", "SECRET", "hunter2", "hunter2".sha256Hex] {
            XCTAssertFalse(report.plainText.contains(secret), "в отчёте не должно быть секретов")
        }
    }

    func testDiagnosticsShowsStationFallbackWhenInverterFails() async {
        let h = makeHarness(handler: router(device: nil))
        let report = await h.client.diagnose()

        XCTAssertEqual(report.snapshot?.socPercent, 76)
        XCTAssertEqual(report.snapshot?.sourceUpdatedAt, t0, "цифры станции")
        XCTAssertEqual(report.steps.filter { !$0.ok }.map(\.title), ["device/latest недоступен"])
        XCTAssertEqual(report.steps.last?.detail?.contains("станция"), true, report.plainText)
    }

    func testDiagnosticsReportsFailure() async {
        let h = makeHarness(handler: router(token: Fixture.tokenRejected))
        let report = await h.client.diagnose()
        XCTAssertNil(report.snapshot)
        XCTAssertEqual(report.steps.last?.ok, false)
        XCTAssertFalse(report.plainText.contains("SECRET"))
    }
}
