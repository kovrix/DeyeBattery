import SwiftUI

@main
struct DeyeBatteryWatchApp: App {
    @StateObject private var model = AppModel()

    init() {
        // Сессия нужна сразу при запуске: система будит приложение в фоне, чтобы доставить ключи с телефона.
        WatchReceiver.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            WatchContentView()
                .environmentObject(model)
        }
    }
}
