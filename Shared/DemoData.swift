import Foundation

/// Выдуманные данные для демо-режима, плейсхолдера виджета и превью.
enum DemoData {
    /// Разряд: свет пропал, дом питается от батареи.
    static func snapshot(now: Date = Date()) -> BatterySnapshot {
        BatterySnapshot(
            socPercent: 76, batteryNetW: -1450, loadW: 1520, pvW: 180, gridW: 0,
            sourceUpdatedAt: now.addingTimeInterval(-120), fetchedAt: now, stationName: "Дом", capacityKWh: 4.8, reservePercent: 20
        )
    }

    /// Заряд от солнца.
    static func charging(now: Date = Date()) -> BatterySnapshot {
        BatterySnapshot(
            socPercent: 45, batteryNetW: 2300, loadW: 600, pvW: 3100, gridW: 0,
            sourceUpdatedAt: now.addingTimeInterval(-60), fetchedAt: now, stationName: "Дом", capacityKWh: 4.8, reservePercent: 20
        )
    }

    /// Низкий заряд при разряде.
    static func low(now: Date = Date()) -> BatterySnapshot {
        BatterySnapshot(
            socPercent: 12, batteryNetW: -900, loadW: 950, pvW: 0, gridW: 0,
            sourceUpdatedAt: now.addingTimeInterval(-90), fetchedAt: now, stationName: "Дом", capacityKWh: 4.8, reservePercent: 20
        )
    }
}
