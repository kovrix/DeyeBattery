import Foundation

/// Префикс идентификаторов (bundle ID, App Group, Keychain). Задаётся при сборке: BUNDLE_ID_PREFIX в
/// Config.xcconfig или Local.xcconfig. В Info.plist каждой цели он попадает ключом DeyeBundlePrefix,
/// отсюда его читают приложение, виджеты и часы, чтобы все ходили в одну общую App Group и один Keychain.
enum BundleConfig {
    /// Запасное значение, если ключа нет (например, в тестах без приложения-хозяина).
    static let fallbackPrefix = "com.example"

    static let prefix: String = resolvePrefix(from: Bundle.main.infoDictionary ?? [:])

    static func resolvePrefix(from info: [String: Any]) -> String {
        guard let value = info["DeyeBundlePrefix"] as? String,
              !value.isEmpty,
              !value.contains("$(") // не подставилась переменная сборки
        else { return fallbackPrefix }
        return value
    }

    static func appGroupID(prefix: String = BundleConfig.prefix) -> String {
        "group.\(prefix).DeyeBattery"
    }

    static func keychainService(prefix: String = BundleConfig.prefix) -> String {
        "\(prefix).DeyeBattery"
    }
}
