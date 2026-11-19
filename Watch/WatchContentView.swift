import SwiftUI
import WidgetKit

/// Экран приложения на часах: раскладка повторяет medium-виджет, кнопка обновления по центру.
struct WatchContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ScrollView {
            VStack(spacing: 10) {
                content
                if showsRefresh { refreshButton }
            }
            .frame(maxWidth: .infinity)
        }
        .task {
            await model.refresh()
            WatchReceiver.shared.requestCredentialsIfMissing()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    await model.refresh()
                    WatchReceiver.shared.requestCredentialsIfMissing()
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchCredentialsDidChange)) { _ in
            Task { await model.refresh() }
        }
    }

    /// Пока ключей нет, обновлять нечего: кнопку не показываем.
    private var showsRefresh: Bool {
        if case .needsSetup = model.state { return false }
        return true
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .data(let snapshot, let now, let isOffline):
            WatchBatteryCard(snapshot: snapshot, now: now, isOffline: isOffline)
        case .needsSetup:
            message(symbol: "gearshape", title: "Нужна настройка", detail: "Откройте приложение на iPhone и нажмите «Сохранить и проверить».")
        case .unavailable(let text):
            message(symbol: "exclamationmark.triangle", title: "Нет данных", detail: text)
        }
    }

    private var refreshButton: some View {
        Button {
            Task { await model.refresh() }
        } label: {
            Label(model.isRefreshing ? "Обновляю…" : "Обновить", systemImage: "arrow.clockwise")
                .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .disabled(model.isRefreshing)
        .frame(width: 150)
    }

    private func message(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.title3).foregroundStyle(.secondary)
            Text(title).font(.headline)
            Text(detail).font(.footnote).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }
}
