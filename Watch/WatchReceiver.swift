import Foundation
import WatchConnectivity
import WidgetKit

extension Notification.Name {
    /// Телефон прислал новые данные входа (или стёр их): экран часов обновляется.
    static let watchCredentialsDidChange = Notification.Name("watchCredentialsDidChange")
}

/// Принимает от телефона данные входа и кладёт их в Keychain часов. Ключи в логи не пишем.
final class WatchReceiver: NSObject, WCSessionDelegate, @unchecked Sendable {
    static let shared = WatchReceiver()

    private let secrets: SecretStore = KeychainSecretStore()
    private let store = SharedStore()

    func activate() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        requestCredentialsIfMissing()
    }

    /// Ключей нет (например, приложение переустановили): просим телефон прислать их заново.
    /// Пока предыдущая просьба в пути, новую не шлём.
    func requestCredentialsIfMissing() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated,
              secrets.loadCredentials() == nil,
              session.outstandingUserInfoTransfers.isEmpty else { return }
        session.transferUserInfo(WatchRequest.userInfo)
    }

    func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard let command = WatchCommand(userInfo: userInfo) else { return }
        command.apply(secrets: secrets, shared: store)
        // Виджет часов подхватит новые данные сразу, не дожидаясь своего расписания.
        WidgetCenter.shared.reloadAllTimelines()
        DispatchQueue.main.async {
            NotificationCenter.default.post(name: .watchCredentialsDidChange, object: nil)
        }
    }
}
