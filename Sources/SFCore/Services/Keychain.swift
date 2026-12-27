import Foundation
import Security

/// Secrets live only in the macOS Keychain, on this device, and are never logged or written to files.
public enum SecretID: String, CaseIterable, Sendable {
    case twelveData, goldAPI, databento, financialJuice, anthropic
    public var nameAr: String { switch self { case .twelveData: return "Twelve Data"; case .goldAPI: return "gold-api.com"; case .databento: return "Databento"; case .financialJuice: return "FinancialJuice"; case .anthropic: return "Claude API" } }
}
public enum Keychain {
    public static let service = "com.futures-ai.app"
    private static func q(_ account: String, _ service: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }
    @discardableResult public static func set(_ value: String, _ account: String, service: String = service) -> Bool {
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if v.isEmpty { return remove(account, service: service) }
        let data = Data(v.utf8)
        let up = SecItemUpdate(q(account, service) as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if up == errSecSuccess { return true }
        var a = q(account, service); a[kSecValueData as String] = data
        a[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(a as CFDictionary, nil) == errSecSuccess
    }
    public static func get(_ account: String, service: String = service) -> String? {
        var a = q(account, service); a[kSecReturnData as String] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(a as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
    /// Existence check without reading the secret.
    public static func has(_ account: String, service: String = service) -> Bool { SecItemCopyMatching(q(account, service) as CFDictionary, nil) == errSecSuccess }
    @discardableResult public static func remove(_ account: String, service: String = service) -> Bool {
        let s = SecItemDelete(q(account, service) as CFDictionary); return s == errSecSuccess || s == errSecItemNotFound
    }
}
/// Removes anything that looks like a credential before text reaches a log.
public enum Redact {
    private static let rx = try! NSRegularExpression(pattern: #"(db-[A-Za-z0-9]{6,}|fj_[A-Za-z0-9_\-]{4,}|sk-ant-[A-Za-z0-9_\-]{6,}|(?i)(apikey|api_key|token|x-api-key|authorization)["'=: ]+[^\s"'&|]{4,})"#)
    public static func clean(_ s: String) -> String { rx.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "[محجوب]") }
}
