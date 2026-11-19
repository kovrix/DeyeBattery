import XCTest

final class WatchSyncTests: XCTestCase {
    private func makeStore() -> SharedStore {
        let suite = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return SharedStore(defaults: defaults)
    }

    /// Телефон: ключи, токен и настройки заданы.
    private func makePhone() -> (secrets: InMemorySecretStore, shared: SharedStore) {
        let secrets = InMemorySecretStore(
            credentials: .sample,
            token: StoredToken(accessToken: "abc.def.ghi", issuedAt: t0, expiresAt: t0.addingTimeInterval(86_400))
        )
        let shared = makeStore()
        shared.stationId = 1234567
        shared.stationName = "Home"
        shared.inverterSN = "SN123"
        shared.invertBatterySign = true
        shared.batteryCapacityKWh = 4.8
        shared.reservePercent = 25
        return (secrets, shared)
    }

    private func payload(from phone: (secrets: InMemorySecretStore, shared: SharedStore)) throws -> WatchPayload {
        try XCTUnwrap(WatchPayload.make(secrets: phone.secrets, shared: phone.shared))
    }

    // MARK: Состав и формат

    func testNoPayloadWithoutCredentials() {
        XCTAssertNil(WatchPayload.make(secrets: InMemorySecretStore(), shared: makeStore()))
    }

    func testCommandSurvivesTheUserInfoRoundTrip() throws {
        let command = WatchCommand.update(try payload(from: makePhone()))
        XCTAssertEqual(WatchCommand(userInfo: command.userInfo), command)
        XCTAssertEqual(WatchCommand(userInfo: WatchCommand.wipe.userInfo), .wipe)
        XCTAssertEqual(command.userInfo[WatchCommand.digestKey] as? String, command.digest)
    }

    func testUnknownOrBrokenMessagesAreIgnored() {
        XCTAssertNil(WatchCommand(userInfo: [:]))
        XCTAssertNil(WatchCommand(userInfo: ["v": 99, "kind": "wipe"]), "чужая версия формата")
        XCTAssertNil(WatchCommand(userInfo: ["v": 1, "kind": "reboot"]))
        XCTAssertNil(WatchCommand(userInfo: ["v": 1, "kind": "update", "payload": Data("oops".utf8)]))
        XCTAssertNil(WatchCommand(userInfo: ["v": 1, "kind": "update"]))
    }

    func testDigestChangesOnlyWhenTheContentDoes() throws {
        let phone = makePhone()
        let first = WatchCommand.update(try payload(from: phone))
        XCTAssertEqual(first.digest, WatchCommand.update(try payload(from: phone)).digest)

        phone.shared.stationName = "Other"
        XCTAssertNotEqual(first.digest, WatchCommand.update(try payload(from: phone)).digest)
        XCTAssertEqual(WatchCommand.wipe.digest, "wipe")
    }

    func testDigestDoesNotRevealSecrets() throws {
        let command = WatchCommand.update(try payload(from: makePhone()))
        for secret in ["abc.def.ghi", "SECRET", "hunter2".sha256Hex] {
            XCTAssertFalse(command.digest.contains(secret))
        }
    }

    // MARK: Применение на часах

    func testUpdateFillsTheWatchStores() throws {
        let phone = makePhone()
        let watchSecrets = InMemorySecretStore()
        let watchShared = makeStore()

        WatchCommand.update(try payload(from: phone)).apply(secrets: watchSecrets, shared: watchShared)

        XCTAssertEqual(watchSecrets.loadCredentials(), .sample)
        XCTAssertEqual(watchSecrets.loadToken()?.accessToken, "abc.def.ghi")
        XCTAssertEqual(watchShared.stationId, 1234567)
        XCTAssertEqual(watchShared.stationName, "Home")
        XCTAssertEqual(watchShared.inverterSN, "SN123")
        XCTAssertTrue(watchShared.invertBatterySign)
        XCTAssertEqual(watchShared.batteryCapacityKWh, 4.8)
        XCTAssertEqual(watchShared.reservePercent, 25)
    }

    func testWatchKeepsItsOwnNewerToken() throws {
        let watchSecrets = InMemorySecretStore(
            credentials: .sample,
            token: StoredToken(accessToken: "watch-own", issuedAt: t0.addingTimeInterval(3600), expiresAt: t0.addingTimeInterval(90_000))
        )
        WatchCommand.update(try payload(from: makePhone())).apply(secrets: watchSecrets, shared: makeStore())
        XCTAssertEqual(watchSecrets.loadToken()?.accessToken, "watch-own", "токен телефона старше")

        let older = InMemorySecretStore(
            credentials: .sample,
            token: StoredToken(accessToken: "watch-old", issuedAt: t0.addingTimeInterval(-3600), expiresAt: t0.addingTimeInterval(80_000))
        )
        WatchCommand.update(try payload(from: makePhone())).apply(secrets: older, shared: makeStore())
        XCTAssertEqual(older.loadToken()?.accessToken, "abc.def.ghi", "токен телефона новее")
    }

    func testChangedCredentialsDropTheOldTokenFailureAndSnapshot() throws {
        let watchSecrets = InMemorySecretStore(
            credentials: .sample,
            token: StoredToken(accessToken: "old-account", issuedAt: t0, expiresAt: t0.addingTimeInterval(86_400))
        )
        let watchShared = makeStore()
        watchShared.authFailure = AuthFailure(at: t0, fingerprint: "x", message: "m")
        watchShared.lastSnapshot = DemoData.snapshot(now: t0)

        var other = DeyeCredentials.sample
        other.login = "other@example.com"
        var newPayload = try payload(from: makePhone())
        newPayload.credentials = other
        newPayload.token = nil
        WatchCommand.update(newPayload).apply(secrets: watchSecrets, shared: watchShared)

        XCTAssertEqual(watchSecrets.loadCredentials()?.login, "other@example.com")
        XCTAssertNil(watchSecrets.loadToken(), "токен чужого аккаунта не годится")
        XCTAssertNil(watchShared.authFailure)
        XCTAssertNil(watchShared.lastSnapshot)
    }

    func testWipeClearsEverythingOnTheWatch() throws {
        let watchSecrets = InMemorySecretStore()
        let watchShared = makeStore()
        WatchCommand.update(try payload(from: makePhone())).apply(secrets: watchSecrets, shared: watchShared)
        watchShared.lastSnapshot = DemoData.snapshot(now: t0)

        WatchCommand.wipe.apply(secrets: watchSecrets, shared: watchShared)

        XCTAssertNil(watchSecrets.loadCredentials())
        XCTAssertNil(watchSecrets.loadToken())
        XCTAssertNil(watchShared.stationId)
        XCTAssertNil(watchShared.inverterSN)
        XCTAssertNil(watchShared.lastSnapshot)
    }

    // MARK: Просьба часов

    func testWatchRequestIsRecognisedAndIsNotACommand() {
        XCTAssertTrue(WatchRequest.isRequest(WatchRequest.userInfo))
        XCTAssertNil(WatchCommand(userInfo: WatchRequest.userInfo), "часам такое сообщение не приказ")
        XCTAssertFalse(WatchRequest.isRequest(WatchCommand.wipe.userInfo), "приказ телефона не просьба")
        XCTAssertFalse(WatchRequest.isRequest(["v": 99, "kind": "need"]), "чужая версия формата")
        XCTAssertFalse(WatchRequest.isRequest([:]))
    }

    // MARK: Отметка о доставке

    func testDeliveredDigestIsStored() {
        let shared = makeStore()
        XCTAssertNil(shared.watchSyncedDigest)
        shared.watchSyncedDigest = "abc"
        XCTAssertEqual(shared.watchSyncedDigest, "abc")
        shared.watchSyncedDigest = nil
        XCTAssertNil(shared.watchSyncedDigest)
    }
}
