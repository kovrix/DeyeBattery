import XCTest

final class SigningTests: XCTestCase {
    private let ru = Locale(identifier: "ru_RU")
    private let utc = TimeZone(identifier: "UTC")!
    private let expiry = ISO8601DateFormatter().date(from: "2026-11-15T17:03:00Z")!

    /// Профиль подписи: двоичный CMS-контейнер с XML-plist внутри.
    private func profile(plistBody: String = "<key>ExpirationDate</key><date>2026-11-16T17:03:11Z</date>") -> Data {
        var data = Data([0x30, 0x82, 0x0A, 0xFF, 0x06, 0x09, 0x2A, 0x86]) // начало контейнера
        data.append(Data(("<?xml version=\"1.0\" encoding=\"UTF-8\"?>"
            + "<!DOCTYPE plist PUBLIC \"-//Apple//DTD PLIST 1.0//EN\" \"http://www.apple.com/DTDs/PropertyList-1.0.dtd\">"
            + "<plist version=\"1.0\"><dict><key>Name</key><string>iOS Team Provisioning Profile</string>\(plistBody)</dict></plist>").utf8))
        data.append(Data([0xA0, 0x82, 0x01, 0x00, 0xFF, 0xFE])) // подпись после plist
        return data
    }

    private func notice(remaining: TimeInterval) -> SigningNotice {
        SigningNotice(expiresAt: expiry, now: expiry.addingTimeInterval(-remaining), locale: ru, timeZone: utc)
    }

    // MARK: Профиль

    func testReadsExpirationFromProfileInsideBinaryEnvelope() {
        let date = SigningInfo.expirationDate(fromProfile: profile())
        XCTAssertEqual(date, ISO8601DateFormatter().date(from: "2026-11-16T17:03:11Z"))
    }

    func testBrokenProfilesGiveNil() {
        XCTAssertNil(SigningInfo.expirationDate(fromProfile: Data([1, 2, 3])))
        XCTAssertNil(SigningInfo.expirationDate(fromProfile: profile(plistBody: "<key>Other</key><string>x</string>")))
        XCTAssertNil(SigningInfo.expirationDate(fromProfile: Data("<?xml no plist end".utf8)))
    }

    func testTestBundleHasNoProfile() {
        XCTAssertNil(SigningInfo.expirationDate(in: Bundle(for: SigningTests.self)), "в симуляторе профиля нет")
    }

    // MARK: Текст строки

    func testNoticeIsQuietWhileMoreThanTwoDaysLeft() {
        let result = notice(remaining: 5 * 86_400)
        XCTAssertEqual(result.level, .ok)
        XCTAssertTrue(result.text.hasPrefix("Подпись действует ещё 5 дн, до "), result.text)
        XCTAssertTrue(result.text.contains("17:03"), result.text)
        XCTAssertFalse(result.text.contains("renew.sh"), "обычная строка без подсказки")

        let edge = notice(remaining: 49 * 3600)
        XCTAssertEqual(edge.level, .ok)
        XCTAssertTrue(edge.text.contains("ещё 2 дн"), edge.text)
    }

    func testNoticeWarnsWithinTwoDays() {
        let day = notice(remaining: 47 * 3600)
        XCTAssertEqual(day.level, .soon)
        XCTAssertTrue(day.text.contains("истекает через 1 дн"), day.text)
        XCTAssertTrue(day.text.hasSuffix("до 15 нояб., 17:03. Обновите её на Маке: scripts/renew.sh."), day.text)

        XCTAssertEqual(notice(remaining: 48 * 3600).level, .soon, "ровно два дня уже предупреждение")
        XCTAssertTrue(notice(remaining: 5 * 3600 + 600).text.contains("через 5 ч"))
        XCTAssertTrue(notice(remaining: 30 * 60).text.contains("меньше чем через час"))
    }

    func testNoticeWhenExpired() {
        let result = notice(remaining: -60)
        XCTAssertEqual(result.level, .expired)
        XCTAssertTrue(result.text.contains("истекла"), result.text)
        XCTAssertTrue(result.text.hasSuffix("Обновите её на Маке: scripts/renew.sh."), result.text)
        XCTAssertEqual(notice(remaining: 0).level, .expired)
    }

    func testDateTextIsShortAndRussian() {
        let text = SigningNotice.dateText(expiry, locale: ru, timeZone: utc)
        XCTAssertTrue(text.contains("нояб"), text)
        XCTAssertTrue(text.contains("15"), text)
        XCTAssertTrue(text.contains("17:03"), text)
    }

    // MARK: Напоминание

    func testReminderFiresADayBeforeTheEnd() {
        let now = expiry.addingTimeInterval(-5 * 86_400)
        XCTAssertEqual(
            SigningReminder.fireDate(expiresAt: expiry, now: now, alreadyScheduledFor: nil),
            expiry.addingTimeInterval(-86_400)
        )
    }

    func testReminderComesAlmostImmediatelyWhenLessThanADayIsLeft() {
        let now = expiry.addingTimeInterval(-10 * 3600)
        XCTAssertEqual(
            SigningReminder.fireDate(expiresAt: expiry, now: now, alreadyScheduledFor: nil),
            now.addingTimeInterval(SigningReminder.minDelay)
        )
    }

    func testNoReminderAfterTheEnd() {
        XCTAssertNil(SigningReminder.fireDate(expiresAt: expiry, now: expiry.addingTimeInterval(1), alreadyScheduledFor: nil))
    }

    func testReminderIsNotRepeatedForTheSameExpiryButIsForANewOne() {
        let now = expiry.addingTimeInterval(-10 * 3600)
        XCTAssertNil(
            SigningReminder.fireDate(expiresAt: expiry, now: now, alreadyScheduledFor: expiry.timeIntervalSince1970),
            "для этой даты уже поставлено"
        )
        let older = expiry.addingTimeInterval(-7 * 86_400).timeIntervalSince1970
        XCTAssertNotNil(SigningReminder.fireDate(expiresAt: expiry, now: now, alreadyScheduledFor: older), "приложение пересобрали")
    }

    func testReminderFlagSurvivesInStore() {
        let suite = "test.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        let shared = SharedStore(defaults: defaults)
        XCTAssertNil(shared.signingReminderFor)
        shared.signingReminderFor = expiry.timeIntervalSince1970
        XCTAssertEqual(SharedStore(defaults: defaults).signingReminderFor, expiry.timeIntervalSince1970)
        shared.signingReminderFor = nil
        XCTAssertNil(shared.signingReminderFor)
    }
}
