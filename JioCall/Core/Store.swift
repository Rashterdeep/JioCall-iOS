import Foundation
import Security

final class AppStore {
    static let shared = AppStore()

    private let defaults = UserDefaults.standard
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    private enum Keys {
        static let account = "jiocall.account.v1"
        static let settings = "jiocall.settings.v1"
        static let recents = "jiocall.recents.v1"
        static let passwordService = "com.rashterdeep.jiocall.sip"
        static let passwordAccount = "active_sip_password"
    }

    private init() {
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    func loadAccount() -> SipAccount? {
        guard let data = defaults.data(forKey: Keys.account),
              var account = try? decoder.decode(SipAccount.self, from: data) else {
            return nil
        }
        if let secret = loadPassword(), !secret.isEmpty {
            account.password = secret
        }
        return account
    }

    func saveAccount(_ account: SipAccount?) {
        guard var account else {
            defaults.removeObject(forKey: Keys.account)
            deletePassword()
            return
        }
        let secret = account.password
        savePassword(secret)
        // Store password in Keychain rather than plain UserDefaults.
        account.password = ""
        if let data = try? encoder.encode(account) {
            defaults.set(data, forKey: Keys.account)
        }
    }

    func loadSettings() -> AppSettings {
        guard let data = defaults.data(forKey: Keys.settings),
              let settings = try? decoder.decode(AppSettings.self, from: data) else {
            var initial = AppSettings()
            initial.deviceName = JioClient.defaultDeviceName()
            return initial
        }
        var copy = settings
        if copy.deviceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            copy.deviceName = JioClient.defaultDeviceName()
        }
        return copy
    }

    func saveSettings(_ settings: AppSettings) {
        if let data = try? encoder.encode(settings) {
            defaults.set(data, forKey: Keys.settings)
        }
    }

    func loadRecents() -> [CallLogEntry] {
        guard let data = defaults.data(forKey: Keys.recents),
              let items = try? decoder.decode([CallLogEntry].self, from: data) else {
            return []
        }
        return items
    }

    func saveRecents(_ recents: [CallLogEntry]) {
        let trimmed = Array(recents.prefix(200))
        if let data = try? encoder.encode(trimmed) {
            defaults.set(data, forKey: Keys.recents)
        }
    }

    // MARK: - Keychain

    private func savePassword(_ password: String) {
        let encoded = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Keys.passwordService,
            kSecAttrAccount as String: Keys.passwordAccount,
        ]
        SecItemDelete(query as CFDictionary)
        guard !password.isEmpty else { return }
        var insert = query
        insert[kSecValueData as String] = encoded
        insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(insert as CFDictionary, nil)
    }

    private func loadPassword() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Keys.passwordService,
            kSecAttrAccount as String: Keys.passwordAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func deletePassword() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Keys.passwordService,
            kSecAttrAccount as String: Keys.passwordAccount,
        ]
        SecItemDelete(query as CFDictionary)
    }
}
