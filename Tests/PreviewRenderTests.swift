import SwiftUI
import WidgetKit
import XCTest

/// Рисует «контактные листы» виджета во всех семействах и состояниях в PNG.
/// Запускается только если задана переменная PREVIEW_OUT_DIR (через TEST_RUNNER_PREVIEW_OUT_DIR).
@MainActor
final class PreviewRenderTests: XCTestCase {
    func testRenderPreviewSheets() throws {
        guard let path = ProcessInfo.processInfo.environment["PREVIEW_OUT_DIR"], !path.isEmpty else {
            throw XCTSkip("PREVIEW_OUT_DIR не задан — пропускаю рендер превью")
        }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        let now = Date()
        let scenarios: [(String, BatteryViewState)] = [
            ("Разряд 76% (свет пропал)", .data(DemoData.snapshot(now: now), now: now, isOffline: false)),
            ("Заряд 45% (солнце)", .data(DemoData.charging(now: now), now: now, isOffline: false)),
            ("Низкий заряд 12%", .data(DemoData.low(now: now), now: now, isOffline: false)),
            ("Данные устарели (30 мин)", .data(DemoData.snapshot(now: now.addingTimeInterval(-1800)), now: now, isOffline: false)),
            ("Нет связи, показан кэш", .data(DemoData.snapshot(now: now.addingTimeInterval(-600)), now: now, isOffline: true)),
            ("Нужна настройка", .needsSetup),
            ("Ошибка без кэша", .unavailable("Нет связи: нет интернета."))
        ]

        try render(HomeSheet(scenarios: scenarios).environment(\.colorScheme, .light), to: directory.appendingPathComponent("home-light.png"))
        try render(HomeSheet(scenarios: scenarios).environment(\.colorScheme, .dark), to: directory.appendingPathComponent("home-dark.png"))
        try render(LockSheet(scenarios: scenarios).environment(\.colorScheme, .dark), to: directory.appendingPathComponent("lock.png"))

        // Строка про срок подписи внизу экрана приложения.
        let lines: [(String, SigningNotice)] = [
            ("Обычно (больше 2 дней)", SigningNotice(expiresAt: now.addingTimeInterval(5 * 86_400 + 3600), now: now)),
            ("За 2 дня и меньше", SigningNotice(expiresAt: now.addingTimeInterval(30 * 3600), now: now)),
            ("Истекла", SigningNotice(expiresAt: now.addingTimeInterval(-60), now: now))
        ]
        try render(SigningSheet(lines: lines).environment(\.colorScheme, .light), to: directory.appendingPathComponent("signing-light.png"))
        try render(SigningSheet(lines: lines).environment(\.colorScheme, .dark), to: directory.appendingPathComponent("signing-dark.png"))

        // Экран приложения на часах (размер 45 мм: 198 × 242 pt).
        // Как у вас на деле: без панелей. Отдельный экран с солнцем (три чипа) и с устаревшими данными.
        var discharging = DemoData.snapshot(now: now)
        discharging.pvW = 0
        var gridCharging = DemoData.charging(now: now)
        gridCharging.socPercent = 92
        gridCharging.batteryNetW = 965
        gridCharging.loadW = 280
        gridCharging.pvW = 0
        gridCharging.gridW = 1290
        var gridIdle = DemoData.charging(now: now)
        gridIdle.socPercent = 100
        gridIdle.batteryNetW = 0
        gridIdle.loadW = 420
        gridIdle.pvW = 0
        gridIdle.gridW = 430
        var cached = DemoData.snapshot(now: now.addingTimeInterval(-600))
        cached.pvW = 0
        let watchScenarios: [(String, BatteryViewState)] = [
            ("Свет есть: батарея полная", .data(gridIdle, now: now, isOffline: false)),
            ("Свет пропал: разряд 76%", .data(discharging, now: now, isOffline: false)),
            ("Свет есть: заряд 92%", .data(gridCharging, now: now, isOffline: false)),
            ("С солнцем (три чипа)", .data(DemoData.charging(now: now), now: now, isOffline: false)),
            ("Нет связи", .data(cached, now: now, isOffline: true))
        ]
        try render(WatchSheet(scenarios: watchScenarios).environment(\.colorScheme, .dark), to: directory.appendingPathComponent("watch.png"))
    }

    /// Рисует иконку приложения 1024×1024. Запускается только при заданной ICON_OUT_PATH (через TEST_RUNNER_ICON_OUT_PATH).
    func testRenderAppIcon() throws {
        guard let path = ProcessInfo.processInfo.environment["ICON_OUT_PATH"], !path.isEmpty else {
            throw XCTSkip("ICON_OUT_PATH не задан — иконку не рисую")
        }
        let icon = ZStack {
            LinearGradient(
                colors: [Color(red: 0.20, green: 0.78, blue: 0.35), Color(red: 0.09, green: 0.48, blue: 0.24)],
                startPoint: .top,
                endPoint: .bottom
            )
            Image(systemName: "bolt.batteryblock.fill")
                .font(.system(size: 520, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: 1024, height: 1024)

        let renderer = ImageRenderer(content: icon)
        renderer.scale = 1
        renderer.isOpaque = true
        guard let data = renderer.uiImage?.pngData() else {
            XCTFail("ImageRenderer не вернул иконку")
            return
        }
        try data.write(to: URL(fileURLWithPath: path))
    }

    private func render<V: View>(_ view: V, to url: URL) throws {
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        guard let image = renderer.uiImage, let data = image.pngData() else {
            XCTFail("ImageRenderer не вернул картинку для \(url.lastPathComponent)")
            return
        }
        try data.write(to: url)
    }
}

private struct RefreshStub: View {
    var body: some View {
        Image(systemName: "arrow.clockwise")
            .font(.system(size: 11, weight: .bold))
            .frame(width: 22, height: 22)
            .background(.quaternary, in: Circle())
    }
}

private struct HomeSheet: View {
    let scenarios: [(String, BatteryViewState)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(scenarios.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    Text(scenarios[index].0).font(.caption).foregroundStyle(.secondary)
                    HStack(spacing: 12) {
                        card(index, .systemSmall, CGSize(width: 170, height: 170))
                        card(index, .systemMedium, CGSize(width: 364, height: 170))
                    }
                }
            }
        }
        .padding(16)
        .background(Color(uiColor: .systemBackground))
    }

    private func card(_ index: Int, _ family: WidgetFamily, _ size: CGSize) -> some View {
        BatteryWidgetContent(state: scenarios[index].1) { RefreshStub() }
            .environment(\.forcedWidgetFamily, family)
            .padding(16) // имитация полей виджета
            .frame(width: size.width, height: size.height)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }
}

private struct LockSheet: View {
    let scenarios: [(String, BatteryViewState)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(scenarios.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    Text(scenarios[index].0).font(.caption).foregroundStyle(.white.opacity(0.6))
                    HStack(spacing: 12) {
                        cell(index, .accessoryCircular, CGSize(width: 76, height: 76))
                        cell(index, .accessoryRectangular, CGSize(width: 172, height: 76))
                        cell(index, .accessoryInline, CGSize(width: 257, height: 26))
                    }
                }
            }
        }
        .padding(16)
        .background(Color.black)
    }

    private func cell(_ index: Int, _ family: WidgetFamily, _ size: CGSize) -> some View {
        BatteryWidgetContent(state: scenarios[index].1) { EmptyView() }
            .environment(\.forcedWidgetFamily, family)
            .foregroundStyle(.white)
            .frame(width: size.width, height: size.height)
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: family == .accessoryCircular ? 38 : 12))
    }
}

/// Экраны часов рядом: чёрный экран 198 × 242 pt, карточка и кнопка «Обновить» по центру (кнопка нарисована заглушкой).
private struct WatchSheet: View {
    let scenarios: [(String, BatteryViewState)]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(0..<((scenarios.count + 1) / 2), id: \.self) { row in
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(scenarios.indices.filter { $0 / 2 == row }), id: \.self) { index in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(scenarios[index].0).font(.caption2).foregroundStyle(.white.opacity(0.6))
                            screen(index)
                        }
                    }
                }
            }
        }
        .padding(16)
        .background(Color(white: 0.12))
    }

    @ViewBuilder
    private func screen(_ index: Int) -> some View {
        VStack(spacing: 10) {
            if case .data(let snapshot, let now, let isOffline) = scenarios[index].1 {
                WatchBatteryCard(snapshot: snapshot, now: now, isOffline: isOffline)
            }
            Label("Обновить", systemImage: "arrow.clockwise")
                .font(.system(size: 14, weight: .medium))
                .frame(width: 150, height: 34)
                .background(Color(white: 0.17), in: Capsule())
        }
        .padding(.horizontal, 10)
        .padding(.top, 30)
        .frame(width: 198, height: 242, alignment: .top)
        .background(Color.black, in: RoundedRectangle(cornerRadius: 40, style: .continuous))
    }
}

private struct SigningSheet: View {
    let lines: [(String, SigningNotice)]

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            ForEach(lines.indices, id: \.self) { index in
                VStack(alignment: .leading, spacing: 4) {
                    Text(lines[index].0).font(.caption2).foregroundStyle(.tertiary)
                    SigningNoticeLine(notice: lines[index].1)
                }
            }
        }
        .padding(16)
        .frame(width: 360, alignment: .leading)
        .background(Color(uiColor: .systemBackground))
    }
}
