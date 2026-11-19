import SwiftUI
import WidgetKit

struct ContentView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    /// nil в симуляторе и у сборок без профиля подписи: тогда строки про срок нет.
    @State private var signingExpiresAt = SigningInfo.expirationDate()

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    card
                    details
                    actions
                    help
                    signing
                }
                .padding(16)
            }
            .navigationTitle("Батарея Deye")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    NavigationLink {
                        SettingsView()
                    } label: {
                        Image(systemName: "gearshape")
                    }
                    .accessibilityLabel("Настройки")
                }
            }
            .refreshable { await model.refresh() }
        }
        .task {
            await model.refresh()
            PhoneWatchSync.shared.syncIfNeeded()
        }
        .task { await ExpiryReminder.scheduleIfNeeded(shared: model.shared) }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task {
                    await model.refresh()
                    PhoneWatchSync.shared.syncIfNeeded()
                }
            }
        }
    }

    // MARK: - Блоки

    private var card: some View {
        BatteryWidgetContent(state: model.state) { EmptyView() }
            .environment(\.forcedWidgetFamily, .systemMedium)
            .padding(16)
            .frame(maxWidth: 380, minHeight: 170, maxHeight: 170)
            .background(
                Color(uiColor: .secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 24, style: .continuous)
            )
    }

    @ViewBuilder
    private var details: some View {
        if case .data(let snapshot, let now, let isOffline) = model.state {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Заряд", value: "\(Fmt.percentValue(snapshot.socPercent))%")
                LabeledContent("Батарея", value: batteryText(snapshot))
                LabeledContent("Солнце", value: Fmt.powerOrDash(snapshot.pvW))
                LabeledContent("Дом", value: Fmt.powerOrDash(snapshot.loadW))
                LabeledContent("Сеть", value: Fmt.powerOrDash(snapshot.gridW))
                LabeledContent("Данные от", value: Fmt.ageText(snapshot.age(at: now)))
                if let name = snapshot.stationName {
                    LabeledContent("Станция", value: name)
                }
                if isOffline, let message = model.shared.lastErrorMessage {
                    Text(message).font(.footnote).foregroundStyle(.orange)
                }
            }
            .padding(16)
            .background(
                Color(uiColor: .secondarySystemBackground),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
        }
    }

    private var actions: some View {
        VStack(spacing: 10) {
            Button {
                Task { await model.refresh() }
            } label: {
                HStack {
                    if model.isRefreshing { ProgressView().controlSize(.small) }
                    Text(model.isRefreshing ? "Обновляю…" : "Обновить сейчас")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.isRefreshing)

            NavigationLink {
                DebugView()
            } label: {
                Label("Диагностика", systemImage: "stethoscope")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    private var help: some View {
        VStack(alignment: .leading, spacing: 8) {
            if case .needsSetup = model.state {
                Text("С чего начать").font(.headline)
                Text("1. Зарегистрируйте приложение на developer.deyecloud.com и получите AppID и AppSecret.\n2. Откройте «Настройки» (шестерёнка) и введите ключи, а также логин и пароль от Deye Cloud.\n3. Нажмите «Сохранить и проверить».")
                Link("Открыть developer.deyecloud.com", destination: URL(string: "https://developer.deyecloud.com")!)
                Button("Показать демо-данные") {
                    model.shared.demoMode = true
                    Task { await model.refresh() }
                }
            }
            Text("Как добавить виджет").font(.headline)
            Text("Нажмите и удерживайте пустое место на экране «Домой», затем «+» и выберите «Батарея Deye». Для экрана блокировки: нажмите и удерживайте его, затем «Настроить».")
        }
        .font(.footnote)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Срок подписи: бесплатный Apple ID отключает приложение через 7 дней.
    @ViewBuilder
    private var signing: some View {
        if let expiresAt = signingExpiresAt {
            SigningNoticeLine(notice: SigningNotice(expiresAt: expiresAt, now: Date()))
        }
    }

    private func batteryText(_ snapshot: BatterySnapshot) -> String {
        let power = Fmt.powerOrDash(snapshot.batteryNetW.map { abs($0) })
        return "\(snapshot.direction.title), \(power)"
    }
}
