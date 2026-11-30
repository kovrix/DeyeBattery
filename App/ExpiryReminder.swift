import Foundation
import UserNotifications

/// Локальное напоминание о конце подписи. Его ставим заранее: оно сработает, даже если приложение не запущено.
/// Сервер и push не нужны.
enum ExpiryReminder {
    static let identifier = "signing-expiry"

    static func scheduleIfNeeded(shared: SharedStore, now: Date = Date()) async {
        guard let expiresAt = SigningInfo.expirationDate(),
              let fireDate = SigningReminder.fireDate(
                  expiresAt: expiresAt,
                  now: now,
                  alreadyScheduledFor: shared.signingReminderFor
              ) else { return }

        // Системный диалог появляется один раз. Без разрешения напоминания не будет, а строка в приложении останется.
        let center = UNUserNotificationCenter.current()
        guard (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }

        let content = UNMutableNotificationContent()
        content.title = "Батарея Deye"
        content.body = "Подпись приложения истекает \(SigningNotice.dateText(expiresAt)): после этого виджет перестанет обновляться. Подключите iPhone к Маку и запустите scripts/renew.sh."
        content.sound = .default

        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fireDate)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        // Одинаковый идентификатор: новое напоминание заменяет прежнее.
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        do {
            try await center.add(request)
            shared.signingReminderFor = expiresAt.timeIntervalSince1970
        } catch {
            // Не вышло поставить: попробуем при следующем запуске.
        }
    }
}
