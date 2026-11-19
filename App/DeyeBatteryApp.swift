import SwiftUI

@main
struct DeyeBatteryApp: App {
    @StateObject private var model = AppModel()

    init() {
        // Канал с часами включаем сразу при запуске.
        PhoneWatchSync.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
        }
    }
}
