import Foundation
import Security

/// Stores API keys in the login keychain. Each falls back to an environment variable.
enum Keychain {
    enum Key: String, CaseIterable {
        case anthropic = "anthropic-api-key"
        /// The OpenAI-compatible cleanup service.
        case openai = "openai-api-key"
        /// The OpenAI-compatible speech service, when it differs from the cleanup one.
        case speech = "speech-api-key"

        var environmentVariable: String {
            switch self {
            case .anthropic: return "ANTHROPIC_API_KEY"
            case .openai: return "OPENAI_API_KEY"
            case .speech: return "LOCALFLOW_SPEECH_API_KEY"
            }
        }
    }

    private static let service = "LocalFlow"
    private static var cache: [Key: String?] = [:]

    static func get(_ key: Key) -> String? {
        if let cached = cache[key] { return cached }
        var value: String?
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
        ]
        var result: CFTypeRef?
        if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let data = result as? Data {
            value = String(data: data, encoding: .utf8)
        }
        if value?.isEmpty ?? true {
            value = ProcessInfo.processInfo.environment[key.environmentVariable]
        }
        if value?.isEmpty ?? true { value = nil }
        cache[key] = .some(value)
        return value
    }

    /// Saves the key; nil or empty removes it.
    static func set(_ key: Key, _ value: String?) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        if let value, !value.isEmpty {
            var item = base
            item[kSecValueData as String] = Data(value.utf8)
            SecItemAdd(item as CFDictionary, nil)
        }
        cache[key] = nil
    }
}
