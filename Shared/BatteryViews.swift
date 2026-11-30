import SwiftUI
import WidgetKit

// Вью виджета. Лежат в Shared, чтобы их использовали виджет, приложение и тесты (рендер превью).
// Кнопка обновления передаётся снаружи: в виджете это кнопка с App Intent, в приложении и тестах — заглушка.

// MARK: - Оформление

enum BatteryStyle {
    static func color(forSOC soc: Double) -> Color {
        if soc >= 50 { return .green }
        if soc >= 20 { return .orange }
        return .red
    }

    static func symbol(forSOC soc: Double) -> String {
        switch soc {
        case ..<13: return "battery.0percent"
        case ..<38: return "battery.25percent"
        case ..<63: return "battery.50percent"
        case ..<88: return "battery.75percent"
        default: return "battery.100percent"
        }
    }
}

extension BatteryDirection {
    var tint: Color {
        switch self {
        case .charging: return .green
        case .discharging: return .orange
        case .idle, .unknown: return .secondary
        }
    }
}

// MARK: - Мелкие элементы

struct SOCBar: View {
    var fraction: Double
    var color: Color

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(color.opacity(0.22))
                Capsule()
                    .fill(color)
                    .frame(width: proxy.size.width * CGFloat(min(1, max(0, fraction))))
            }
        }
        .frame(height: 6)
    }
}

struct SOCRing: View {
    var fraction: Double
    var color: Color
    var lineWidth: CGFloat

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.22), lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: CGFloat(min(1, max(0, fraction))))
                .stroke(color, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
        }
    }
}

struct PowerLine: View {
    let snapshot: BatterySnapshot

    var body: some View {
        let direction = snapshot.direction

        HStack(spacing: 4) {
            Image(systemName: direction.symbolName).foregroundStyle(direction.tint)
            Text(Fmt.powerOrDash(snapshot.batteryNetW.map { abs($0) })).fontWeight(.semibold)
            Text(direction.title).foregroundStyle(.secondary)
        }
        .font(.caption)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

/// «Хватит ≈ 1 ч 45 мин» — только при разряде и заданной ёмкости.
struct RuntimeLabel: View {
    let snapshot: BatterySnapshot

    var body: some View {
        if let estimate = snapshot.estimate {
            HStack(spacing: 4) {
                Image(systemName: estimate.isCharging ? "bolt.fill" : "clock.fill").foregroundStyle(estimate.isCharging ? Color.green : Color.orange)
                Text("\(estimate.title) \(estimate.text)").fontWeight(.semibold)
            }
            .font(.caption)
            .lineLimit(1)
            .minimumScaleFactor(0.8)
        }
    }
}

struct FreshnessLabel: View {
    let snapshot: BatterySnapshot
    let now: Date
    let isOffline: Bool
    /// Для узких экранов (часы): «нет связи» и возраст данных идут двумя строками.
    var stacked = false

    var body: some View {
        let stale = snapshot.isStale(at: now)
        let age = Fmt.ageText(snapshot.age(at: now))
        let warn = isOffline || stale
        HStack(alignment: stacked ? .top : .center, spacing: 3) {
            if warn {
                Image(systemName: isOffline ? "wifi.slash" : "exclamationmark.triangle.fill")
            }
            if stacked && isOffline {
                VStack(alignment: .leading, spacing: 0) {
                    Text("нет связи")
                    Text(age)
                }
            } else {
                Text(isOffline ? "нет связи · \(age)" : age)
            }
        }
        .font(.caption2)
        .foregroundStyle(warn ? Color.orange : Color.secondary)
        .lineLimit(1)
        .minimumScaleFactor(0.8)
    }
}

struct MetricRow: View {
    let symbol: String
    let tint: Color
    let label: String
    let value: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 16)
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).fontWeight(.semibold).lineLimit(1).minimumScaleFactor(0.8)
        }
        .font(.caption)
    }
}

/// Строка про срок подписи внизу экрана приложения: серая, за два дня до конца оранжевая, после конца красная.
struct SigningNoticeLine: View {
    let notice: SigningNotice

    var body: some View {
        Label {
            Text(notice.text)
        } icon: {
            Image(systemName: notice.level == .ok ? "hourglass" : "hourglass.bottomhalf.filled")
        }
        .font(.footnote.weight(notice.level == .ok ? .regular : .semibold))
        .foregroundStyle(color)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var color: Color {
        switch notice.level {
        case .ok: return .secondary
        case .soon: return .orange
        case .expired: return .red
        }
    }
}

// MARK: - Корневое вью

/// Позволяет показать вид конкретного семейства вне WidgetKit (в приложении и тестах):
/// системное значение `widgetFamily` доступно только для чтения.
private struct ForcedWidgetFamilyKey: EnvironmentKey {
    static let defaultValue: WidgetFamily? = nil
}

extension EnvironmentValues {
    var forcedWidgetFamily: WidgetFamily? {
        get { self[ForcedWidgetFamilyKey.self] }
        set { self[ForcedWidgetFamilyKey.self] = newValue }
    }
}

struct BatteryWidgetContent<Refresh: View>: View {
    @Environment(\.widgetFamily) private var systemFamily
    @Environment(\.forcedWidgetFamily) private var forcedFamily
    private let state: BatteryViewState
    private let refresh: Refresh

    private var family: WidgetFamily { forcedFamily ?? systemFamily }

    init(state: BatteryViewState, @ViewBuilder refresh: () -> Refresh) {
        self.state = state
        self.refresh = refresh()
    }

    var body: some View {
        switch state {
        case .data(let snapshot, let now, let isOffline):
            dataView(snapshot, now: now, isOffline: isOffline)
        case .needsSetup:
            MessageView(symbol: "gearshape", title: "Нужна настройка", detail: "Откройте приложение и введите ключи Deye", family: family)
        case .unavailable(let message):
            MessageView(symbol: "exclamationmark.triangle", title: "Нет данных", detail: message, family: family)
        }
    }

    @ViewBuilder
    private func dataView(_ snapshot: BatterySnapshot, now: Date, isOffline: Bool) -> some View {
        switch family {
        case .accessoryCircular:
            CircularBatteryView(snapshot: snapshot, now: now)
        case .accessoryRectangular:
            RectangularBatteryView(snapshot: snapshot, now: now, isOffline: isOffline)
        case .accessoryInline:
            InlineBatteryView(snapshot: snapshot)
        #if os(watchOS)
        case .accessoryCorner:
            CornerBatteryView(snapshot: snapshot, now: now)
        default:
            RectangularBatteryView(snapshot: snapshot, now: now, isOffline: isOffline)
        #else
        case .systemMedium:
            MediumBatteryView(snapshot: snapshot, now: now, isOffline: isOffline, refresh: refresh)
        default:
            SmallBatteryView(snapshot: snapshot, now: now, isOffline: isOffline, refresh: refresh)
        #endif
        }
    }
}

// MARK: - Home Screen

private struct SmallBatteryView<Refresh: View>: View {
    let snapshot: BatterySnapshot
    let now: Date
    let isOffline: Bool
    let refresh: Refresh

    var body: some View {
        let color = BatteryStyle.color(forSOC: snapshot.clampedSOC)
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "house.fill").font(.caption).foregroundStyle(.secondary)
                Text(Fmt.powerOrDash(snapshot.totalDrawW))
                    .font(.caption.weight(.bold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 0)
                refresh
            }
            HStack(alignment: .firstTextBaseline, spacing: 1) {
                Text(Fmt.percentValue(snapshot.socPercent))
                    .font(.system(size: 38, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("%")
                    .font(.system(size: 20, weight: .semibold, design: .rounded))
                    .foregroundStyle(.secondary)
            }
            .foregroundStyle(color)
            SOCBar(fraction: snapshot.clampedSOC / 100, color: color)
            PowerLine(snapshot: snapshot)
            RuntimeLabel(snapshot: snapshot)
            Spacer(minLength: 0)
            FreshnessLabel(snapshot: snapshot, now: now, isOffline: isOffline)
        }
    }
}

private struct MediumBatteryView<Refresh: View>: View {
    let snapshot: BatterySnapshot
    let now: Date
    let isOffline: Bool
    let refresh: Refresh

    var body: some View {
        let direction = snapshot.direction
        let color = BatteryStyle.color(forSOC: snapshot.clampedSOC)

        HStack(spacing: 14) {
            VStack(spacing: 4) {
                VerticalBattery(fraction: snapshot.clampedSOC / 100, color: color)
                Text("\(Fmt.percentValue(snapshot.socPercent))%")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
            }
            .frame(width: 62)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text("Потребление").font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                    FreshnessLabel(snapshot: snapshot, now: now, isOffline: isOffline)
                }
                Text(Fmt.powerOrDash(snapshot.totalDrawW))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                HStack(spacing: 4) {
                    Image(systemName: direction.symbolName).foregroundStyle(direction.tint)
                    Text("\(direction.title) \(Fmt.powerOrDash(snapshot.batteryNetW.map { abs($0) }))")
                }
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                if let estimate = snapshot.estimate {
                    Text("\(estimate.title) \(estimate.text)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
                HStack(spacing: 4) {
                    SourceChips(snapshot: snapshot)
                    Spacer(minLength: 0)
                    refresh
                }
            }
        }
    }
}

/// Вертикальная батарея: контур, заметный фон «пустой» части и заливка по заряду.
struct VerticalBattery: View {
    var fraction: Double
    var color: Color
    /// Ширина в пунктах: 56 в medium-виджете, уже на экране часов.
    var width: CGFloat = 56

    var body: some View {
        VStack(spacing: 2) {
            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(color.opacity(0.6))
                .frame(width: width * 0.32, height: 4)
            GeometryReader { proxy in
                ZStack(alignment: .bottom) {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(Color.gray.opacity(0.28))
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(color)
                        .frame(height: max(0, (proxy.size.height - 6) * CGFloat(min(1, max(0, fraction)))))
                        .padding(3)
                }
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(color.opacity(0.7), lineWidth: 2)
                )
            }
        }
        .frame(width: width)
    }
}

/// Сеть / Батарея (/ Солнце, если есть выработка): подсвечено то, что питает дом.
struct SourceChips: View {
    let snapshot: BatterySnapshot
    /// Короткие подписи и тесные поля: для узких экранов (часы), когда три чипа не помещаются.
    var compact = false

    var body: some View {
        let active = snapshot.activeSources
        HStack(spacing: 4) {
            chip("Сеть", active.contains(.grid), .blue)
            chip(compact ? "Бат." : "Батарея", active.contains(.battery), .orange)
            if (snapshot.pvW ?? 0) > 20 { chip(compact ? "Солн." : "Солнце", active.contains(.solar), .yellow) }
        }
    }

    private func chip(_ title: String, _ isOn: Bool, _ tint: Color) -> some View {
        Text(title)
            .font(.caption2.weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .padding(.horizontal, compact ? 5 : 7)
            .padding(.vertical, 3)
            .foregroundStyle(isOn ? Color.white : Color.secondary)
            .background(isOn ? tint : Color.secondary.opacity(0.15), in: Capsule())
    }
}

// MARK: - Экран приложения на часах

/// Карточка на экране часов: раскладка как у medium-виджета (батарея и процент слева, потребление справа).
struct WatchBatteryCard: View {
    let snapshot: BatterySnapshot
    let now: Date
    let isOffline: Bool

    var body: some View {
        let color = BatteryStyle.color(forSOC: snapshot.clampedSOC)
        let direction = snapshot.direction

        HStack(alignment: .top, spacing: 8) {
            VStack(spacing: 3) {
                VerticalBattery(fraction: snapshot.clampedSOC / 100, color: color, width: 40)
                    .frame(height: 82)
                Text("\(Fmt.percentValue(snapshot.socPercent))%")
                    .font(.system(size: 17, weight: .bold, design: .rounded))
                    .foregroundStyle(color)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7) // «100%» иначе переносится на две строки
            }
            .frame(width: 44)

            VStack(alignment: .leading, spacing: 2) {
                // Время данных рядом с заголовком, если помещается; на узких часах или при длинной подписи
                // («нет связи · 12 мин назад») оно уходит под заголовок, а не обрезается.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        Text("Потребление").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        Spacer(minLength: 0)
                        FreshnessLabel(snapshot: snapshot, now: now, isOffline: isOffline)
                    }
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Потребление").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        FreshnessLabel(snapshot: snapshot, now: now, isOffline: isOffline, stacked: true)
                    }
                }
                Text(Fmt.powerOrDash(snapshot.totalDrawW))
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                HStack(spacing: 4) {
                    Image(systemName: direction.symbolName).foregroundStyle(direction.tint)
                    Text("\(direction.title) \(Fmt.powerOrDash(snapshot.batteryNetW.map { abs($0) }))")
                }
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                // «До 100%» — пока идёт заряд; «хватит» — всегда: пока свет есть, по нагрузке дома.
                if let hours = snapshot.chargeHours {
                    estimateLine(BatteryEstimate(isCharging: true, hours: hours))
                }
                if let hours = snapshot.backupRuntimeHours {
                    estimateLine(BatteryEstimate(isCharging: false, hours: hours))
                }
                // Два чипа помещаются с полными подписями; с солнцем (три чипа) берём короткие.
                ViewThatFits(in: .horizontal) {
                    SourceChips(snapshot: snapshot)
                    SourceChips(snapshot: snapshot, compact: true)
                }
                .padding(.top, 4)
            }
        }
    }

    private func estimateLine(_ estimate: BatteryEstimate) -> some View {
        Text("\(estimate.title) \(estimate.text)")
            .font(.caption2)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

// MARK: - Lock Screen

private struct CircularBatteryView: View {
    let snapshot: BatterySnapshot
    let now: Date

    var body: some View {
        ZStack {
            AccessoryWidgetBackground()
            SOCRing(fraction: snapshot.clampedSOC / 100, color: .primary, lineWidth: 4)
                .padding(4)
            VStack(spacing: -2) {
                Text(Fmt.percentValue(snapshot.socPercent))
                    .font(.system(size: 19, weight: .bold, design: .rounded))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Image(systemName: snapshot.direction.symbolName)
                    .font(.system(size: 8, weight: .bold))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Fmt.accessibilityLabel(for: snapshot, now: now))
    }
}

/// Угол циферблата Apple Watch (показывается только на watchOS): заряд в углу, шкала по ободу.
struct CornerBatteryView: View {
    let snapshot: BatterySnapshot
    let now: Date

    var body: some View {
        VStack(spacing: -1) {
            Text("\(Fmt.percentValue(snapshot.socPercent))%")
                .font(.system(size: 20, weight: .bold, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Image(systemName: snapshot.direction.symbolName)
                .font(.system(size: 9, weight: .bold))
        }
        .widgetLabel {
            ProgressView(value: snapshot.clampedSOC, total: 100)
                .tint(BatteryStyle.color(forSOC: snapshot.clampedSOC))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Fmt.accessibilityLabel(for: snapshot, now: now))
    }
}

private struct RectangularBatteryView: View {
    let snapshot: BatterySnapshot
    let now: Date
    let isOffline: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 4) {
                Image(systemName: BatteryStyle.symbol(forSOC: snapshot.clampedSOC))
                Text("\(Fmt.percentValue(snapshot.socPercent))%").font(.headline)
                Spacer(minLength: 0)
                Image(systemName: "house.fill").font(.caption)
                Text(Fmt.powerOrDash(snapshot.totalDrawW)).font(.caption)
            }
            SOCBar(fraction: snapshot.clampedSOC / 100, color: .primary)
            HStack(spacing: 4) {
                FreshnessLabel(snapshot: snapshot, now: now, isOffline: isOffline)
                Spacer(minLength: 0)
                #if os(watchOS)
                // На часах — всегда «на сколько хватит»: пока свет есть, по нагрузке дома.
                if let hours = snapshot.backupRuntimeHours {
                    Text(Fmt.duration(hours: hours)).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                #else
                if let estimate = snapshot.estimate {
                    Text(estimate.isCharging ? "→100% \(estimate.text)" : estimate.text).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.8)
                }
                #endif
            }
        }
        .padding(.horizontal, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Fmt.accessibilityLabel(for: snapshot, now: now))
    }
}

private struct InlineBatteryView: View {
    let snapshot: BatterySnapshot

    var body: some View {
        let direction = snapshot.direction

        let power = Fmt.powerOrDash(snapshot.totalDrawW)
        let runtime = snapshot.estimate.map { " · " + $0.text } ?? ""
        Label(
            snapshot.estimate?.isCharging == true ? "\(Fmt.percentValue(snapshot.socPercent))% → 100%\(runtime)" : "\(Fmt.percentValue(snapshot.socPercent))% \(direction.arrow) \(power)\(runtime)",
            systemImage: BatteryStyle.symbol(forSOC: snapshot.clampedSOC)
        )
    }
}

// MARK: - Сообщения

private struct MessageView: View {
    let symbol: String
    let title: String
    let detail: String
    let family: WidgetFamily

    var body: some View {
        switch family {
        case .accessoryInline:
            Label(title, systemImage: symbol)
        #if os(watchOS)
        case .accessoryCorner:
            Image(systemName: symbol).widgetLabel(title)
        #endif
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: symbol).font(.title3)
            }
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(title, systemImage: symbol)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(detail).font(.caption2).lineLimit(2)
            }
            .padding(.horizontal, 4)
        default:
            VStack(spacing: 6) {
                Image(systemName: symbol).font(.title2).foregroundStyle(.secondary)
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(detail)
                    .font(.caption)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}
