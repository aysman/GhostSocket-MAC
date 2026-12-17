// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import Security
import MRNGCore

/// TOFU (Trust On First Use) certificate fingerprint store for RDP endpoints (host:port) backed by macOS Keychain.
enum TrustedRDPCertificates {
    private static let legacyKey = "trustedRDPCertificates"
    private static let service = "pl.aysman.GhostSocket.rdp-certs"
    private static let account = "trusted-rdp-fingerprints-v1"

    private static func storageKey(host: String, port: Int) -> String {
        "\(host.lowercased()):\(port)"
    }

    private static func loadAll() -> [String: String] {
        // Jednorazowa migracja z UserDefaults do Keychain
        if let legacy = UserDefaults.standard.dictionary(forKey: legacyKey) as? [String: String], !legacy.isEmpty {
            saveAll(legacy)
            UserDefaults.standard.removeObject(forKey: legacyKey)
            return legacy
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private static func saveAll(_ dict: [String: String]) {
        guard let data = try? JSONEncoder().encode(dict) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    static func fingerprint(forHost host: String, port: Int) -> String? {
        guard !host.isEmpty else { return nil }
        return loadAll()[storageKey(host: host, port: port)]
    }

    static func allEntries() -> [(endpoint: String, fingerprint: String)] {
        loadAll()
            .map { (endpoint: $0.key, fingerprint: $0.value) }
            .sorted { $0.endpoint < $1.endpoint }
    }

    static func remove(endpoint: String) {
        var dict = loadAll()
        dict.removeValue(forKey: endpoint)
        saveAll(dict)
    }

    static func removeAll() {
        saveAll([:])
    }

    static func save(fingerprint: String, forHost host: String, port: Int) {
        guard !host.isEmpty else { return }
        var dict = loadAll()
        let key = storageKey(host: host, port: port)
        if fingerprint.isEmpty {
            dict.removeValue(forKey: key)
        } else {
            dict[key] = fingerprint
        }
        saveAll(dict)
    }
}


/// Cross-platform `CertificateTrustStore` adapter backed by `TrustedRDPCertificates`.
final class MacOSRDPCertificateTrustStore: CertificateTrustStore {
    static let shared = MacOSRDPCertificateTrustStore()

    func trustedFingerprint(forHost host: String, port: Int) -> String? {
        TrustedRDPCertificates.fingerprint(forHost: host, port: port)
    }

    func trustFingerprint(_ fingerprint: String, forHost host: String, port: Int) {
        TrustedRDPCertificates.save(fingerprint: fingerprint, forHost: host, port: port)
    }

    func removeTrustedFingerprint(forHost host: String, port: Int) {
        TrustedRDPCertificates.save(fingerprint: "", forHost: host, port: port)
    }
}
