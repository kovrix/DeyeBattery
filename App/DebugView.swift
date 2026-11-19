import SwiftUI

/// Диагностика: ходит по шагам (вход → станции → station/latest → device/latest) и показывает сырые ответы,
/// чтобы подтвердить реальные имена полей и знак мощности батареи.
struct DebugView: View {
    @EnvironmentObject private var model: AppModel
    @State private var report: DiagnosticsReport?
    @State private var isRunning = false

    var body: some View {
        List {
            if isRunning {
                HStack(spacing: 10) {
                    ProgressView()
                    Text("Проверяю подключение…")
                }
            }
            if let report {
                Section("Шаги") {
                    ForEach(report.steps) { step in
                        VStack(alignment: .leading, spacing: 4) {
                            Label(step.title, systemImage: step.ok ? "checkmark.circle.fill" : "xmark.octagon.fill")
                                .foregroundStyle(step.ok ? Color.green : Color.red)
                            if let detail = step.detail {
                                Text(detail)
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                        }
                    }
                }
                if let json = report.deviceLatestJSON {
                    Section("device/latest (сырой ответ)") {
                        Text(json)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                if let json = report.stationLatestJSON {
                    Section("station/latest (сырой ответ)") {
                        Text(json)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                if let json = report.stationListJSON {
                    Section("station/list (сырой ответ)") {
                        Text(json)
                            .font(.system(.caption2, design: .monospaced))
                            .textSelection(.enabled)
                    }
                }
                Section {
                    Button("Скопировать отчёт") {
                        UIPasteboard.general.string = report.plainText
                    }
                } footer: {
                    Text("В сыром ответе могут быть название и адрес станции — не публикуйте его. Токена и ключей в отчёте нет.")
                }
            }
        }
        .navigationTitle("Диагностика")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Повторить") { Task { await run() } }
                    .disabled(isRunning)
            }
        }
        .task { await run() }
    }

    private func run() async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }
        let client = DeyeCloudClient(secrets: model.secrets, shared: model.shared)
        report = await client.diagnose()
        await model.refresh()
    }
}
