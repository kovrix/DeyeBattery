import Foundation
import Security

// Секреты (ключи приложения, хэш пароля, токен) живут только в Keychain.
// Ничего из этого не пишем в логи и не показываем в диагностике.

enum LoginKind: String, Codable, CaseIterable, Sendable {
    case email, username, mobile

    var title: String {
        switch self {
        case .email: return "Email"
        case .username: return "Имя пользователя"
        case .mobile: return "Телефон"
        }
    }
}

struct DeyeCredentials: Codable, Equatable, Sendable {
    static let defaultBaseURL = "https://eu1-developer.deyecloud.com/v1.0"

    var baseURL: String = DeyeCredentials.defaultBaseURL
    var appId: String
    var appSecret: String
    var loginKind: LoginKind = .email
    var login: String
    var countryCode: String = ""
    /// SHA-256 пароля (hex, нижний регистр). Сам пароль нигде не хранится.
    var passwordSHA256: String

    /// Отпечаток: при смене любых данных входа сбрасывается блокировка повторного входа.
    var fingerprint: String {
        [baseURL, appId, appSecret, loginKind.rawValue, login, countryCode, passwordSHA256]
            .joined(separator: "|")
            .sha256Hex
    }
}

struct StoredToken: Codable, Equatable, Sendable {
    /// Токен без префикса «Bearer ».
    var accessToken: String
    var issuedAt: Date
    var expiresAt: Date
}

protocol SecretStore: Sendable {
    func loadCredentials() -> DeyeCredentials?
    func saveCredentials(_ credentials: DeyeCredentials) throws
    func deleteCredentials()
    func loadToken() -> StoredToken?
    func saveToken(_ token: StoredToken) throws
    func deleteToken()
}

enum KeychainError: Error, LocalizedError {
    case unexpectedStatus(OSStatus)

    var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            return "Keychain вернул ошибку \(status)."
        }
    }
}

/// Keychain с доступом «после первой разблокировки», чтобы виджет мог читать данные
/// при заблокированном телефоне. Общую группу доступа с виджетом задают entitlements:
/// запись без явной группы попадает в первую группу из `keychain-access-groups`.
final class KeychainSecretStore: SecretStore, Sendable {
    private let service: String

    init(service: String = BundleConfig.keychainService()) {
        self.service = service
    }

    private enum Account {
        static let credentials = "credentials"
        static let token = "token"
    }

    func loadCredentials() -> DeyeCredentials? { read(Account.credentials) }
    func saveCredentials(_ credentials: DeyeCredentials) throws { try write(credentials, account: Account.credentials) }
    func deleteCredentials() { delete(Account.credentials) }

    func loadToken() -> StoredToken? { read(Account.token) }
    func saveToken(_ token: StoredToken) throws { try write(token, account: Account.token) }
    func deleteToken() { delete(Account.token) }

    // MARK: - Keychain

    private func baseQuery(_ account: String) -> [CFString: Any] {
        [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account
        ]
    }

    private func read<T: Decodable>(_ account: String) -> T? {
        var query = baseQuery(account)
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func write<T: Encodable>(_ value: T, account: String) throws {
        let data = try JSONEncoder().encode(value)
        let query = baseQuery(account)
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery.merge(attributes) { _, new in new }
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw KeychainError.unexpectedStatus(addStatus) }
        } else if updateStatus != errSecSuccess {
            throw KeychainError.unexpectedStatus(updateStatus)
        }
    }

    private func delete(_ account: String) {
        SecItemDelete(baseQuery(account) as CFDictionary)
    }
}
