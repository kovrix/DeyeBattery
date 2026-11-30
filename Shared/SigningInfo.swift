import Foundation

// Срок действия подписи приложения. Бесплатный Apple ID подписывает сборку на 7 дней: потом приложение и виджет
// перестают запускаться, пока подпись не обновят на Маке (scripts/renew.sh). Дату берём из профиля, вшитого в бандл.

enum SigningInfo {
    /// Дата окончания профиля или nil: в симуляторе и у сборок без профиля (например, из App Store) его нет.
    static func expirationDate(in bundle: Bundle = .main) -> Date? {
        guard let url = bundle.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url) else { return nil }
        return expirationDate(fromProfile: data)
    }

    /// Профиль — подписанный CMS-контейнер, внутри которого лежит обычный XML-plist: вырезаем его по границам тегов.
    static func expirationDate(fromProfile data: Data) -> Date? {
        guard let start = data.range(of: Data("<?xml".utf8)),
              let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex) else { return nil }
        let plist = data.subdata(in: start.lowerBound..<end.upperBound)
        guard let object = try? PropertyListSerialization.propertyList(from: plist, options: [], format: nil),
              let dictionary = object as? [String: Any] else { return nil }
        return dictionary["ExpirationDate"] as? Date
    }
}

/// Что сказать про срок подписи: уровень и готовый текст строки.
struct SigningNotice: Equatable {
    enum Level: Equatable { case ok, soon, expired }

    /// За сколько до конца строка становится предупреждением.
    static let warnWithin: TimeInterval = 2 * 24 * 3600
    /// Что делать. Запуск из Xcode подпись не продлевает, пока прежняя действует; скрипт берёт новую в любой момент.
    static let renewHint = "Обновите её на Маке: scripts/renew.sh."

    let level: Level
    let text: String

    init(expiresAt: Date, now: Date, locale: Locale = .current, timeZone: TimeZone = .current) {
        let remaining = expiresAt.timeIntervalSince(now)
        let until = Self.dateText(expiresAt, locale: locale, timeZone: timeZone)
        let amount = Self.amountText(remaining)
        if remaining <= 0 {
            level = .expired
            text = "Подпись истекла \(until). \(Self.renewHint)"
        } else if remaining <= Self.warnWithin {
            level = .soon
            let when = amount.map { "через \($0)" } ?? "меньше чем через час"
            text = "Подпись истекает \(when), до \(until). \(Self.renewHint)"
        } else {
            level = .ok
            text = "Подпись действует ещё \(amount ?? "меньше часа"), до \(until)"
        }
    }

    /// «5 дн» или «5 ч»; nil, если осталось меньше часа.
    static func amountText(_ interval: TimeInterval) -> String? {
        let hours = Int(interval / 3600)
        if hours >= 24 { return "\(hours / 24) дн" }
        return hours >= 1 ? "\(hours) ч" : nil
    }

    /// «15 нояб., 17:03».
    static func dateText(_ date: Date, locale: Locale = .current, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.setLocalizedDateFormatFromTemplate("d MMM HH:mm")
        return formatter.string(from: date)
    }
}

/// Когда напомнить о конце подписи. Само уведомление ставит приложение (App/ExpiryReminder.swift).
enum SigningReminder {
    /// За сколько до конца напомнить.
    static let leadTime: TimeInterval = 24 * 3600
    /// Если до конца осталось меньше суток, напоминаем почти сразу, но не в ту же секунду.
    static let minDelay: TimeInterval = 60

    /// nil — ставить не нужно: подпись уже истекла или напоминание на эту дату уже поставлено.
    static func fireDate(expiresAt: Date, now: Date, alreadyScheduledFor: Double?) -> Date? {
        guard expiresAt > now else { return nil }
        if let scheduled = alreadyScheduledFor, abs(scheduled - expiresAt.timeIntervalSince1970) < 1 { return nil }
        return max(expiresAt.addingTimeInterval(-leadTime), now.addingTimeInterval(minDelay))
    }
}
