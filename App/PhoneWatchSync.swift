import Foundation
import WatchConnectivity

/// Передаёт часам данные входа. Часы сами ходят в облако Deye, а Keychain между устройствами не общий,
/// поэтому ключи едут через WatchConnectivity (канал шифрует система). В логи ничего не пишем.
@MainActor
final class PhoneWatchSync: NSObject, ObservableObject {
    static let shared = PhoneWatchSync()

    enum Status: Equatable {
        case notSent, unsupported, notPaired, watchAppMissing, sending, upToDate

        var text: String {
            switch self {
            case .notSent: return "ещё не отправлено"
            case .unsupported: return "недоступны"
            case .notPaired: return "не сопряжены"
            case .watchAppMissing: return "приложение на часах не установлено"
            case .sending: return "отправляю ключи…"
            case .upToDate: return "ключи на часах актуальны"
            }
        }
    }

    @Published private(set) var status: Status = .notSent

    private let secrets: SecretStore
    private let store: SharedStore

    init(secrets: SecretStore = KeychainSecretStore(), store: SharedStore = SharedStore()) {
        self.secrets = secrets
        self.store = store
        super.init()
    }

    /// Вызывается один раз при запуске приложения.
    func activate() {
        guard WCSession.isSupported() else {
            status = .unsupported
            return
        }
        let session = WCSession.default
        session.delegate = self
        session.activate()
    }

    /// Отправляет часам данные входа, если они изменились с прошлой доставки. Повторные вызовы безопасны.
    func syncIfNeeded() {
        guard WCSession.isSupported() else { return }
        let session = WCSession.default
        guard session.activationState == .activated else { return }
        guard session.isPaired else {
            status = .notPaired
            return
        }
        guard session.isWatchAppInstalled else {
            status = .watchAppMissing
            return
        }

        let command: WatchCommand = WatchPayload.make(secrets: secrets, shared: store).map(WatchCommand.update) ?? .wipe
        let delivered = store.watchSyncedDigest
        if command.digest == delivered || (command == .wipe && delivered == nil) {
            status = .upToDate
            return
        }
        guard session.outstandingUserInfoTransfers.isEmpty else {
            status = .sending
            return
        }
        session.transferUserInfo(command.userInfo)
        status = .sending
    }
}

extension PhoneWatchSync: WCSessionDelegate {
    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.syncIfNeeded() }
    }

    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}

    nonisolated func sessionDidDeactivate(_ session: WCSession) {
        // Пользователь сменил часы: сессию нужно включить заново.
        session.activate()
    }

    nonisolated func sessionWatchStateDidChange(_ session: WCSession) {
        let installed = session.isWatchAppInstalled
        Task { @MainActor in
            // Приложение с часов удалено: после новой установки ключи нужно отправить заново.
            if !installed { self.store.watchSyncedDigest = nil }
            self.syncIfNeeded()
        }
    }

    /// Часы просят прислать ключи заново: приложение на них переустановили, а телефон помнит, что уже отправлял.
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        guard WatchRequest.isRequest(userInfo) else { return }
        Task { @MainActor in
            self.store.watchSyncedDigest = nil
            self.syncIfNeeded()
        }
    }

    nonisolated func session(_ session: WCSession, didFinish userInfoTransfer: WCSessionUserInfoTransfer, error: Error?) {
        let digest = userInfoTransfer.userInfo[WatchCommand.digestKey] as? String
        Task { @MainActor in
            if error == nil, let digest {
                self.store.watchSyncedDigest = digest
                self.status = .upToDate
            } else {
                // Повторим при следующем запуске или возврате в приложение.
                self.status = .notSent
            }
        }
    }
}
