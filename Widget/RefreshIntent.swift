import AppIntents
import SwiftUI
import WidgetKit

/// Нажатие ⟳ на виджете: запускается без открытия приложения, а перезагрузка таймлайна
/// после App Intent не расходует бюджет обновлений (документация Apple, «Keeping a widget up to date»).
struct RefreshBatteryIntent: AppIntent {
    static let title: LocalizedStringResource = "Обновить батарею"
    static let description = IntentDescription("Запрашивает свежие данные Deye для виджета.")
    static var isDiscoverable: Bool { false }

    func perform() async throws -> some IntentResult {
        WidgetCenter.shared.reloadTimelines(ofKind: BatteryWidget.kind)
        return .result()
    }
}

struct RefreshButton: View {
    var body: some View {
        Button(intent: RefreshBatteryIntent()) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 11, weight: .bold))
                .frame(width: 22, height: 22)
                .background(.quaternary, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Обновить")
    }
}
