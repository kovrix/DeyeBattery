import CryptoKit
import Foundation

extension String {
    /// SHA-256 в виде hex нижнего регистра: именно так API Deye ждёт пароль.
    var sha256Hex: String {
        SHA256.hash(data: Data(utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
