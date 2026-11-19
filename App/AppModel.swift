import SwiftUI
import WidgetKit

@MainActor
final class AppModel: ObservableObject {
    @Published private(set) var state: BatteryViewState
    @Published private(set) var isRefreshing = false

    let secrets: SecretStore
    let shared: SharedStore

    init(secrets: SecretStore = KeychainSecretStore(), shared: SharedStore = SharedStore()) {
        self.secrets = secrets
        self.shared = shared
        if shared.demoMode {
            state = .data(DemoData.snapshot(), now: Date(), isOffline: false)
        } else if let cached = shared.lastSnapshot {
            state = .data(cached, now: Date(), isOffline: true)
        } else if secrets.loadCredentials() == nil {
            state = .needsSetup
        } else {
            state = .unavailable("Загрузка…")
        }
    }

    func refresh() async {
        guard !isRefreshing else { return }
        isRefreshing = true
        defer { isRefreshing = false }
        let outcome = await BatteryLoader(secrets: secrets, shared: shared).load()
        state = outcome.viewState(now: Date())
        // Перезагрузка из открытого приложения не расходует бюджет обновлений виджета.
        WidgetCenter.shared.reloadAllTimelines()
    }
}
