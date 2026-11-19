import Foundation

enum Fmt {
    /// Заряд без знака процента, целым числом.
    static func percentValue(_ soc: Double) -> String {
        String(Int(min(100, max(0, soc)).rounded()))
    }

    /// Мощность: «820 Вт» или «1,5 кВт». Знак показываем только у отрицательных значений.
    static func power(_ watts: Double, locale: Locale = .current) -> String {
        let magnitude = abs(watts)
        let sign = watts < 0 && magnitude.rounded() > 0 ? "\u{2212}" : ""
        if magnitude.rounded() < 1000 {
            return "\(sign)\(Int(magnitude.rounded()))\u{00A0}Вт"
        }
        let formatter = NumberFormatter()
        formatter.locale = locale
        formatter.numberStyle = .decimal
        formatter.minimumFractionDigits = 1
        formatter.maximumFractionDigits = 1
        formatter.roundingMode = .halfUp // 1450 Вт → «1,5 кВт», а не банковское «1,4»
        let text = formatter.string(from: NSNumber(value: magnitude / 1000)) ?? String(format: "%.1f", magnitude / 1000)
        return "\(sign)\(text)\u{00A0}кВт"
    }

    static func powerOrDash(_ watts: Double?, locale: Locale = .current) -> String {
        guard let watts else { return "—" }
        return power(watts, locale: locale)
    }

    /// Длительность с шагом 5 минут: «≈ 1 ч 45 мин», «< 5 мин», «> 24 ч».
    static func duration(hours: Double) -> String {
        let minutes = Int((max(0, hours) * 60 / 5).rounded()) * 5
        if minutes >= 24 * 60 { return "> 24 ч" }
        if minutes < 5 { return "< 5 мин" }
        let h = minutes / 60
        let m = minutes % 60
        if h == 0 { return "≈ \(m) мин" }
        return m == 0 ? "≈ \(h) ч" : "≈ \(h) ч \(m) мин"
    }

    /// Возраст данных словами: «только что», «5 мин назад», «2 ч назад».
    static func ageText(_ age: TimeInterval) -> String {
        let seconds = max(0, age)
        switch seconds {
        case ..<60: return "только что"
        case ..<3600: return "\(Int(seconds / 60)) мин назад"
        case ..<86_400: return "\(Int(seconds / 3600)) ч назад"
        default: return "\(Int(seconds / 86_400)) дн назад"
        }
    }

    static func accessibilityLabel(for snapshot: BatterySnapshot, now: Date, locale: Locale = .current) -> String {
        var parts = ["Батарея \(percentValue(snapshot.socPercent)) процентов"]
        let direction = snapshot.direction
        if direction != .unknown {
            parts.append("\(direction.title) \(powerOrDash(snapshot.batteryNetW.map { abs($0) }, locale: locale))")
        }
        parts.append("данные: \(ageText(snapshot.age(at: now)))")
        return parts.joined(separator: ", ")
    }
}
