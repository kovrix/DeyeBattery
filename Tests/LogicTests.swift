import XCTest

final class LogicTests: XCTestCase {
    private let ru = Locale(identifier: "ru_RU")

    // MARK: Base URL

    func testBaseURLNormalize() {
        XCTAssertEqual(BaseURL.normalize("https://eu1-developer.deyecloud.com/v1.0/"), "https://eu1-developer.deyecloud.com/v1.0")
        XCTAssertEqual(BaseURL.normalize("  https://x.deyecloud.com/v1.0  "), "https://x.deyecloud.com/v1.0")
        XCTAssertNil(BaseURL.normalize("http://eu1-developer.deyecloud.com/v1.0"))
        XCTAssertNil(BaseURL.normalize("eu1-developer.deyecloud.com/v1.0"))
        XCTAssertNil(BaseURL.normalize("https://"))
        XCTAssertNil(BaseURL.normalize(""))
    }

    func testOfficialHost() {
        XCTAssertTrue(BaseURL.isOfficialHost("https://eu1-developer.deyecloud.com/v1.0"))
        XCTAssertTrue(BaseURL.isOfficialHost("https://deyecloud.com/v1.0"))
        XCTAssertFalse(BaseURL.isOfficialHost("https://evil.example.com/v1.0"))
        XCTAssertFalse(BaseURL.isOfficialHost("https://deyecloud.com.evil.com/v1.0"))
    }

    // MARK: Даты

    func testFlexibleDates() {
        let epoch = t0.timeIntervalSince1970
        XCTAssertEqual(FlexibleDate.parse(epoch: epoch), t0)
        XCTAssertEqual(FlexibleDate.parse(epoch: epoch * 1000), t0, "миллисекунды")
        XCTAssertNil(FlexibleDate.parse(epoch: 0))
        XCTAssertNil(FlexibleDate.parse(epoch: -5))

        for text in [
            "2026-11-09T10:00:00Z",
            "2026-11-09T10:00:00.000Z",
            "2026-11-09T10:00:00.000+0000",
            "2026-11-09T12:00:00+02:00",
            "\(Int(epoch))"
        ] {
            let parsed = FlexibleDate.parse(string: text)
            XCTAssertNotNil(parsed, text)
            XCTAssertEqual(parsed?.timeIntervalSince1970 ?? 0, epoch, accuracy: 0.001, text)
        }
        for text in ["", "not a date", "2026-11-09 10:00:00"] {
            XCTAssertNil(FlexibleDate.parse(string: text), "«\(text)» не разбираем: нет часового пояса")
        }
    }

    // MARK: Снимок

    func testStaleness() {
        let snapshot = BatterySnapshot(socPercent: 50, sourceUpdatedAt: t0, fetchedAt: t0.addingTimeInterval(30))
        XCTAssertFalse(snapshot.isStale(at: t0.addingTimeInterval(14 * 60)))
        XCTAssertTrue(snapshot.isStale(at: t0.addingTimeInterval(16 * 60)))
        XCTAssertEqual(snapshot.age(at: t0.addingTimeInterval(-10)), 0, "возраст не бывает отрицательным")

        let noSource = BatterySnapshot(socPercent: 50, fetchedAt: t0)
        XCTAssertEqual(noSource.dataTimestamp, t0, "без времени облака считаем от момента получения")
    }

    func testDirectionThreshold() {
        func direction(_ watts: Double?) -> BatteryDirection {
            BatterySnapshot(socPercent: 50, batteryNetW: watts, fetchedAt: t0).direction
        }
        XCTAssertEqual(direction(nil), .unknown)
        XCTAssertEqual(direction(0), .idle)
        XCTAssertEqual(direction(19), .idle)
        XCTAssertEqual(direction(-19), .idle)
        XCTAssertEqual(direction(21), .charging)
        XCTAssertEqual(direction(-21), .discharging)
    }

    func testRuntimeEstimate() {
        func snapshot(soc: Double, watts: Double?, capacity: Double? = 4.8, reserve: Double? = 10) -> BatterySnapshot {
            BatterySnapshot(socPercent: soc, batteryNetW: watts, fetchedAt: t0, capacityKWh: capacity, reservePercent: reserve)
        }
        // (99 − 10)% × 4,8 кВт·ч = 4272 Вт·ч; при 2430 Вт ≈ 1,76 ч
        XCTAssertEqual(snapshot(soc: 99, watts: -2430).runtimeHours ?? 0, 1.758, accuracy: 0.001)
        XCTAssertNil(snapshot(soc: 99, watts: 500).runtimeHours, "при заряде оценки нет")
        XCTAssertNil(snapshot(soc: 99, watts: -10).runtimeHours, "ожидание — не разряд")
        XCTAssertNil(snapshot(soc: 99, watts: -2000, capacity: nil).runtimeHours)
        XCTAssertEqual(snapshot(soc: 8, watts: -1000).runtimeHours, 0, "ниже минимального заряда")
        XCTAssertEqual(Fmt.duration(hours: 1.758), "≈ 1 ч 45 мин")
        XCTAssertEqual(Fmt.duration(hours: 0.5), "≈ 30 мин")
        XCTAssertEqual(Fmt.duration(hours: 2), "≈ 2 ч")
        XCTAssertEqual(Fmt.duration(hours: 0), "< 5 мин")
        XCTAssertEqual(Fmt.duration(hours: 30), "> 24 ч")
    }

    func testTotalDrawIsHomeLoadPlusCharging() {
        func draw(load: Double?, net: Double?) -> Double? {
            BatterySnapshot(socPercent: 97, batteryNetW: net, loadW: load, fetchedAt: t0).totalDrawW
        }
        XCTAssertEqual(draw(load: 339, net: 956), 1295, "дом + заряд")
        XCTAssertEqual(BatterySnapshot(socPercent: 97, batteryNetW: 956, loadW: 339, gridW: 1350, fetchedAt: t0).totalDrawW, 1350, "готовая мощность сети важнее суммы")
        XCTAssertEqual(BatterySnapshot(socPercent: 97, batteryNetW: -1450, loadW: 1500, gridW: 0, fetchedAt: t0).totalDrawW, 1500, "сети нет — нагрузка дома")
        XCTAssertEqual(draw(load: 1500, net: -1450), 1500, "при разряде — только дом")
        XCTAssertEqual(draw(load: 600, net: nil), 600)
        XCTAssertNil(draw(load: nil, net: 100))
    }

    func testChargeEstimate() {
        func snapshot(soc: Double, watts: Double?, capacity: Double? = 4.8) -> BatterySnapshot {
            BatterySnapshot(socPercent: soc, batteryNetW: watts, fetchedAt: t0, capacityKWh: capacity, reservePercent: 20)
        }
        // 55% × 4,8 кВт·ч = 2640 Вт·ч; при 2300 Вт ≈ 1,15 ч
        XCTAssertEqual(snapshot(soc: 45, watts: 2300).chargeHours ?? 0, 1.148, accuracy: 0.001)
        XCTAssertEqual(snapshot(soc: 45, watts: 2300).estimate, BatteryEstimate(isCharging: true, hours: snapshot(soc: 45, watts: 2300).chargeHours ?? 0))
        XCTAssertNil(snapshot(soc: 100, watts: 300).chargeHours, "уже заряжена")
        XCTAssertNil(snapshot(soc: 45, watts: -500).chargeHours)
        XCTAssertNil(snapshot(soc: 45, watts: 2300, capacity: nil).estimate)
        XCTAssertEqual(snapshot(soc: 99, watts: -2430).estimate?.isCharging, false)
    }

    func testBackupRuntimeUsesHomeLoadWhileGridIsOn() {
        func snapshot(soc: Double, net: Double?, load: Double?, capacity: Double? = 4.8) -> BatterySnapshot {
            BatterySnapshot(socPercent: soc, batteryNetW: net, loadW: load, fetchedAt: t0, capacityKWh: capacity, reservePercent: 20)
        }
        // Свет есть, батарея полная: (100 − 20)% × 4,8 кВт·ч = 3840 Вт·ч; при нагрузке дома 420 Вт ≈ 9,14 ч
        let full = snapshot(soc: 100, net: 0, load: 420)
        XCTAssertNil(full.estimate, "на iPhone в ожидании оценки по-прежнему нет")
        XCTAssertEqual(full.backupRuntimeHours ?? 0, 9.143, accuracy: 0.001)
        XCTAssertEqual(Fmt.duration(hours: 9.143), "≈ 9 ч 10 мин")

        // Идёт заряд: «хватит» по нагрузке дома, «до 100%» остаётся отдельно
        let charging = snapshot(soc: 85, net: 1200, load: 420)
        XCTAssertEqual(charging.backupRuntimeHours ?? 0, 7.429, accuracy: 0.001)
        XCTAssertEqual(charging.chargeHours ?? 0, 0.6, accuracy: 0.001)

        // Света нет: по фактическому разряду, он больше нагрузки на потребление самого инвертора
        let outage = snapshot(soc: 80, net: -470, load: 420)
        XCTAssertEqual(outage.backupRuntimeHours ?? 0, 6.128, accuracy: 0.001)
        XCTAssertEqual(outage.backupRuntimeHours, outage.runtimeHours)

        XCTAssertNil(snapshot(soc: 100, net: 0, load: 420, capacity: nil).backupRuntimeHours, "без ёмкости")
        XCTAssertNil(snapshot(soc: 100, net: 0, load: nil).backupRuntimeHours, "без нагрузки")
        XCTAssertNil(snapshot(soc: 100, net: 0, load: 10).backupRuntimeHours, "нагрузки почти нет")
        XCTAssertEqual(snapshot(soc: 15, net: 0, load: 420).backupRuntimeHours, 0, "ниже минимального заряда")
    }

    func testActiveSources() {
        func sources(net: Double?, pv: Double?) -> Set<PowerSource> {
            BatterySnapshot(socPercent: 50, batteryNetW: net, pvW: pv, fetchedAt: t0).activeSources
        }
        XCTAssertEqual(sources(net: -900, pv: 0), [.battery])
        XCTAssertEqual(sources(net: 300, pv: 0), [.grid])
        XCTAssertEqual(sources(net: 0, pv: nil), [.grid])
        XCTAssertEqual(sources(net: 0, pv: 800), [.solar])
        XCTAssertEqual(sources(net: -500, pv: 800), [.solar, .battery])
        XCTAssertEqual(sources(net: 2300, pv: 1000), [.solar, .grid], "заряд больше выработки — докладывает сеть")
    }

    // MARK: Форматирование

    func testAgeText() {
        XCTAssertEqual(Fmt.ageText(0), "только что")
        XCTAssertEqual(Fmt.ageText(59), "только что")
        XCTAssertEqual(Fmt.ageText(60), "1 мин назад")
        XCTAssertEqual(Fmt.ageText(3599), "59 мин назад")
        XCTAssertEqual(Fmt.ageText(3600), "1 ч назад")
        XCTAssertEqual(Fmt.ageText(90_000), "1 дн назад")
        XCTAssertEqual(Fmt.ageText(-5), "только что")
    }

    func testPowerFormatting() {
        XCTAssertEqual(Fmt.power(0, locale: ru), "0\u{00A0}Вт")
        XCTAssertEqual(Fmt.power(820, locale: ru), "820\u{00A0}Вт")
        XCTAssertEqual(Fmt.power(1520, locale: ru), "1,5\u{00A0}кВт")
        XCTAssertEqual(Fmt.power(1450, locale: ru), "1,5\u{00A0}кВт", "половина округляется вверх")
        XCTAssertEqual(Fmt.power(-2300, locale: ru), "\u{2212}2,3\u{00A0}кВт")
        XCTAssertEqual(Fmt.power(-5, locale: ru), "\u{2212}5\u{00A0}Вт")
        XCTAssertEqual(Fmt.power(999.6, locale: ru), "1,0\u{00A0}кВт", "999,6 Вт округляется до киловатта")
        XCTAssertEqual(Fmt.powerOrDash(nil, locale: ru), "—")
    }

    func testPercentValueIsClamped() {
        XCTAssertEqual(Fmt.percentValue(101), "100")
        XCTAssertEqual(Fmt.percentValue(-3), "0")
        XCTAssertEqual(Fmt.percentValue(76.5), "77")
    }

    // MARK: Таймлайн

    func testTimelineForFreshData() {
        let snapshot = DemoData.snapshot(now: t0)
        let plan = TimelineBuilder.plan(for: .fresh(snapshot), now: t0)

        XCTAssertEqual(plan.items.map(\.date), [t0, t0.addingTimeInterval(300), t0.addingTimeInterval(600)])
        XCTAssertEqual(plan.reloadAt, t0.addingTimeInterval(15 * 60))
        for item in plan.items {
            XCTAssertEqual(item.state, .data(snapshot, now: item.date, isOffline: false))
        }
    }

    func testTimelineMarksOldDataStaleOverTime() throws {
        let old = BatterySnapshot(socPercent: 60, batteryNetW: -300, sourceUpdatedAt: t0.addingTimeInterval(-12 * 60), fetchedAt: t0)
        let plan = TimelineBuilder.plan(for: .fresh(old), now: t0)
        func isStale(_ item: TimelineItem) -> Bool {
            guard case .data(let snapshot, let now, _) = item.state else { return false }
            return snapshot.isStale(at: now)
        }
        XCTAssertFalse(isStale(plan.items[0]))
        XCTAssertTrue(isStale(plan.items[1]), "через 5 минут данным уже больше 15 минут")
    }

    func testTimelineForOfflineAndSetup() {
        let cached = DemoData.snapshot(now: t0)
        let offline = TimelineBuilder.plan(for: .offline(cached: cached, message: "нет связи"), now: t0)
        XCTAssertEqual(offline.items.first?.state, .data(cached, now: t0, isOffline: true))
        XCTAssertEqual(offline.reloadAt, t0.addingTimeInterval(10 * 60))

        let empty = TimelineBuilder.plan(for: .offline(cached: nil, message: "нет связи"), now: t0)
        XCTAssertEqual(empty.items, [TimelineItem(date: t0, state: .unavailable("нет связи"))])

        let setup = TimelineBuilder.plan(for: .needsSetup, now: t0)
        XCTAssertEqual(setup.items, [TimelineItem(date: t0, state: .needsSetup)])
        XCTAssertEqual(setup.reloadAt, t0.addingTimeInterval(30 * 60))
    }

    func testViewStateMapping() {
        let snapshot = DemoData.snapshot(now: t0)
        XCTAssertEqual(LoadOutcome.fresh(snapshot).viewState(now: t0), .data(snapshot, now: t0, isOffline: false))
        XCTAssertEqual(LoadOutcome.demo(snapshot).viewState(now: t0), .data(snapshot, now: t0, isOffline: false))
        XCTAssertEqual(LoadOutcome.offline(cached: snapshot, message: "x").viewState(now: t0), .data(snapshot, now: t0, isOffline: true))
        XCTAssertEqual(LoadOutcome.offline(cached: nil, message: "x").viewState(now: t0), .unavailable("x"))
        XCTAssertEqual(LoadOutcome.needsSetup.viewState(now: t0), .needsSetup)
    }

    // MARK: Загрузчик

    func testLoaderDemoMakesNoNetworkCalls() async {
        let h = makeHarness { _ in
            XCTFail("демо-режим не должен ходить в сеть")
            throw URLError(.badURL)
        }
        h.shared.demoMode = true
        let loader = BatteryLoader(secrets: h.secrets, shared: h.shared, transport: h.transport, clock: { t0 })
        guard case .demo(let snapshot) = await loader.load() else { return XCTFail("ожидали demo") }
        XCTAssertEqual(snapshot.socPercent, 76)
    }

    func testLoaderNeedsSetupWithoutCredentials() async {
        let h = makeHarness(credentials: nil, handler: router())
        let loader = BatteryLoader(secrets: h.secrets, shared: h.shared, transport: h.transport, clock: { t0 })
        let outcome = await loader.load()
        XCTAssertEqual(outcome, .needsSetup)
        XCTAssertTrue(h.transport.requests.isEmpty)
    }

    func testLoaderFreshStoresSnapshotAndOfflineFallsBackToIt() async {
        let h = makeHarness(handler: router())
        let loader = BatteryLoader(secrets: h.secrets, shared: h.shared, transport: h.transport, clock: { t0 })
        guard case .fresh(let fresh) = await loader.load() else { return XCTFail("ожидали fresh") }
        XCTAssertEqual(h.shared.lastSnapshot, fresh)
        XCTAssertNil(h.shared.lastErrorMessage)

        // Сеть пропала: должен вернуться кэш и пометка об ошибке.
        let offline = makeHarness(token: StoredToken(accessToken: "t", issuedAt: t0, expiresAt: t0.addingTimeInterval(86_400))) { _ in
            throw URLError(.notConnectedToInternet)
        }
        offline.shared.stationId = 1
        offline.shared.lastSnapshot = fresh
        let offlineLoader = BatteryLoader(secrets: offline.secrets, shared: offline.shared, transport: offline.transport, clock: { t0 })
        guard case .offline(let cached, let message) = await offlineLoader.load() else { return XCTFail("ожидали offline") }
        XCTAssertEqual(cached, fresh)
        XCTAssertTrue(message.contains("нет интернета"), message)
        XCTAssertEqual(offline.shared.lastErrorMessage, message)
    }
}
