// Adapted from Blitztext (https://github.com/cmagnussen/blitztext-app, MIT),
// BlitztextMac/Services/KeychainService.swift: the generic password query shape (`baseQuery`, read with
// kSecReturnData and kSecMatchLimitOne, add with kSecAttrAccessible) and the found, missing or unavailable read.
import Foundation
import os
import Security
import Synchronization
import UtterCore

/// Generic password item: service = bundle ID, account "groq-api-key". Login keychain, no data protection keychain.
enum KeychainStore {
    enum Lookup: Equatable, CustomStringConvertible {
        case found(String)
        case missing
        /// Locked keychain, denied access prompt, or an item that is not UTF-8 text.
        case unavailable(OSStatus)

        /// Never contains the key, so interpolating a lookup into a log line is safe.
        var description: String {
            switch self {
            case .found: "found"
            case .missing: "missing"
            case .unavailable(let status): "unavailable(\(status))"
            }
        }
    }

    static let account = "groq-api-key"

    /// The result of the one read at launch (or of the last save or delete); nil until then.
    private static let cache = Mutex<Lookup?>(nil)
    private static let log = Logger(subsystem: AppIdentity.bundleID, category: "keychain")

    /// The key from memory. Never touches the Keychain, so it never shows the access prompt or blocks: use it
    /// for the `GroqClient` key closure, which runs at key-down and per request.
    static func cachedGroqKey() -> String? {
        if case .found(let key)? = cache.withLock({ $0 }) { return key }
        return nil
    }

    /// The one Keychain read, at launch and off the main actor. It may show the access prompt (an item saved
    /// by a build with another signature). A denied read stays `.unavailable` until the key is saved again.
    @discardableResult
    static func loadCache() -> Lookup {
        let lookup = lookupGroqKey()
        cache.withLock { $0 = lookup }
        return lookup
    }

    /// True when the launch read was denied or failed, while an item may still exist.
    static var isUnavailable: Bool {
        if case .unavailable? = cache.withLock({ $0 }) { return true }
        return false
    }

    /// May show the macOS Keychain access prompt when the item was saved by a build with another signature.
    private static func lookupGroqKey() -> Lookup {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty else {
                return .unavailable(status)
            }
            return .found(key)
        case errSecItemNotFound:
            return .missing
        default:
            log.error("Keychain read failed: \(status, privacy: .public)")
            return .unavailable(status)
        }
    }

    /// Whether an item exists. Reads attributes only, so it never shows the access prompt (use it at launch).
    static func hasGroqKey() -> Bool {
        var query = baseQuery()
        query[kSecReturnAttributes as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: AnyObject?
        return SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess
    }

    /// Save = delete then add, so the new item's access list trusts the running build. Rejects blank keys and keys
    /// with whitespace inside; surrounding whitespace from a paste is trimmed.
    @discardableResult static func saveGroqKey(_ key: String) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isPlausibleKey(key) else { return false }
        SecItemDelete(baseQuery() as CFDictionary)
        var item = baseQuery()
        item[kSecValueData as String] = Data(key.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        item[kSecAttrLabel as String] = "\(AppIdentity.name) Groq API key"
        let status = SecItemAdd(item as CFDictionary, nil)
        guard status == errSecSuccess else {
            log.error("Keychain save failed: \(status, privacy: .public)")
            cache.withLock { $0 = .missing }
            return false
        }
        cache.withLock { $0 = .found(key) }
        return true
    }

    /// True when no item remains (also when there was none).
    @discardableResult static func deleteGroqKey() -> Bool {
        let status = SecItemDelete(baseQuery() as CFDictionary)
        cache.withLock { $0 = .missing }
        guard status == errSecSuccess || status == errSecItemNotFound else {
            log.error("Keychain delete failed: \(status, privacy: .public)")
            return false
        }
        return true
    }

    #if DEBUG
    /// DEBUG builds only: saves GROQ_API_KEY or Groq_API_KEY from the environment or the repo .env (found by
    /// walking up from this source file) into the Keychain. The key is never displayed or logged.
    @discardableResult static func importDevKeyFromEnv() -> Bool {
        guard let key = EnvFile.groqKey(searchingUpFrom: URL(fileURLWithPath: #filePath)) else {
            log.info("Import from .env: no Groq key found")
            return false
        }
        return saveGroqKey(key)
    }

    /// DEBUG launch task: imports from .env only when the Keychain has no key, so a key entered in Settings wins.
    @discardableResult static func importDevKeyIfMissing() -> Bool {
        guard !hasGroqKey() else { return false }
        return importDevKeyFromEnv()
    }
    #endif

    private static func isPlausibleKey(_ key: String) -> Bool {
        !key.isEmpty && key.count <= 512 && key.unicodeScalars.allSatisfy { $0.isASCII && $0.value > 32 && $0.value < 127 }
    }

    private static func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: AppIdentity.bundleID,
            kSecAttrAccount as String: account,
        ]
    }
}
