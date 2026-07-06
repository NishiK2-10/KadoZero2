//
//  Keychain.swift
//  KadoZero
//
//  トークン類の安全な保存。UserDefaults ではなく Keychain を使う。
//

import Foundation
import Security

enum KeychainStore {
    private static let service = "com.nishik.kadozero2.credentials"

    enum Key: String {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case deviceID = "device_id"
        case userProfile = "user_profile"
    }

    static func set(_ value: String, for key: Key) {
        set(Data(value.utf8), for: key)
    }

    static func set(_ data: Data, for key: Key) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(query as CFDictionary)

        var attributes = query
        attributes[kSecValueData as String] = data
        // 初回アンロック後にアクセス可 / このデバイス限定 (バックアップ移行不可)
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(attributes as CFDictionary, nil)
    }

    static func data(for key: Key) -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess else { return nil }
        return result as? Data
    }

    static func string(for key: Key) -> String? {
        data(for: key).flatMap { String(data: $0, encoding: .utf8) }
    }

    static func remove(_ key: Key) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key.rawValue,
        ]
        SecItemDelete(query as CFDictionary)
    }

    static func clearSession() {
        remove(.accessToken)
        remove(.refreshToken)
        remove(.userProfile)
        // deviceID は端末識別子として残す
    }

    /// 端末ごとに安定した ID。初回生成後は Keychain に保持。
    static func deviceID() -> String {
        if let existing = string(for: .deviceID) { return existing }
        let newID = "ios-" + UUID().uuidString.lowercased()
        set(newID, for: .deviceID)
        return newID
    }
}
