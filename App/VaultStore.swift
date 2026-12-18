// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit
import CommonCrypto
import Foundation
import MRNGCore
import CryptoKit
import Security
import Combine

/// Single credential entry in the central vault (equivalent to an entry in MobaXterm Passwords).
struct VaultCredential: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String          // e.g. "Admin AD", "Root Linux", "Network Switch"
    var username: String
    var domain: String = ""
    var password: String
    var updatedAt: Date = Date()

    var displayTitle: String {
        if domain.isEmpty {
            return "\(name) (\(username))"
        }
        return "\(name) (\(domain)\\\(username))"
    }
}

/// Encrypted envelope persisted in the macOS Keychain.
private struct VaultEnvelope: Codable {
    var version: Int = 2
    var usesMasterPassword: Bool
    var salt: Data?               // 32 bytes for PBKDF2 (when usesMasterPassword == true)
    var iterations: Int = 210_000
    var ciphertext: Data          // AES.GCM.SealedBox.combined (encrypted with Master Key or device Keychain key)
}

enum VaultError: LocalizedError {
    case locked
    case invalidMasterPassword
    case emptyMasterPassword
    case keychainFailure(OSStatus)
    case encodingError

    var errorDescription: String? {
        switch self {
        case .locked:
            return "Magazyn haseł jest zablokowany. Odblokuj go hasłem głównym."
        case .invalidMasterPassword:
            return "Nieprawidłowe hasło główne magazynu."
        case .emptyMasterPassword:
            return "Hasło główne nie może być puste."
        case .keychainFailure(let status):
            return "Błąd systemowego Pęku kluczy (OSStatus: \(status))."
        case .encodingError:
            return "Błąd kodowania lub dekodowania danych magazynu."
        }
    }
}

/// Central credential vault (MobaXterm-style Credential Vault) backed by macOS Keychain + AES-256-GCM.
@MainActor
final class VaultStore: ObservableObject {
    static let shared = VaultStore()

    private let keychainService = "pl.aysman.GhostSocket.vault"
    private let previousKeychainService = "pl.aysman.GhostSocket.credential-vault"
    private let vaultAccount = "master-vault-v1"
    private let deviceKeyAccount = "vault-device-key-v1"
    private let legacyBiometricKeyAccount = "vault-biometric-wrapped-key-v1"

    /// Auto-lock timeout (15 minutes) when Master Password protection is active.
    private let autoLockInterval: TimeInterval = 15 * 60
    private var lastActivityAt: Date = Date()
    private var autoLockTimer: Timer?
    private var sleepObserver: NSObjectProtocol?

    @Published private(set) var credentials: [VaultCredential] = []
    @Published private(set) var isLocked: Bool = false
    @Published private(set) var hasMasterPassword: Bool = false

    private var activeMasterKey: SymmetricKey?
    private var cachedDeviceKey: SymmetricKey?
    private static let legacyBiometricCleanupKey = "vault.legacyBiometricKeyCleanedV1"

    private init() {
        // Run legacy biometric key cleanup only once to avoid extra Keychain access on every launch.
        if !UserDefaults.standard.bool(forKey: Self.legacyBiometricCleanupKey) {
            deleteKeychainItem(service: keychainService, account: legacyBiometricKeyAccount)
            UserDefaults.standard.set(true, forKey: Self.legacyBiometricCleanupKey)
        }
        setupAutoLockObservers()
        reloadMetadata()
    }

    private func setupAutoLockObservers() {
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.lock()
            }
        }

        autoLockTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.hasMasterPassword, !self.isLocked else { return }
                if Date().timeIntervalSince(self.lastActivityAt) >= self.autoLockInterval {
                    self.lock()
                }
            }
        }
    }

    private func touchActivity() {
        lastActivityAt = Date()
    }

    // MARK: - State & Initialization

    func reloadMetadata() {
        guard let data = readKeychainItem(service: keychainService, account: vaultAccount),
              let envelope = try? JSONDecoder().decode(VaultEnvelope.self, from: data) else {
            hasMasterPassword = false
            isLocked = false
            credentials = []
            return
        }

        hasMasterPassword = envelope.usesMasterPassword

        if !envelope.usesMasterPassword {
            if let deviceKey = getOrCreateDeviceKey(),
               let decrypted = try? decryptPayload(envelope.ciphertext, using: deviceKey) {
                credentials = decrypted.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                isLocked = false
            } else if let legacyPlain = try? JSONDecoder().decode([VaultCredential].self, from: envelope.ciphertext) {
                // Jednorazowa migracja starego niezaszyfrowanego envelope v1 -> szyfrowany v2
                credentials = legacyPlain.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                isLocked = false
                try? persist(salt: nil, iterations: 210_000)
            } else {
                credentials = []
                isLocked = true
            }
        } else if let key = activeMasterKey,
                  let decrypted = try? decryptPayload(envelope.ciphertext, using: key) {
            credentials = decrypted.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            isLocked = false
            touchActivity()
        } else {
            credentials = []
            isLocked = true
        }
    }

    // MARK: - Odblokowanie i blokowanie sejfu

    func unlock(withMasterPassword password: String) throws {
        guard let data = readKeychainItem(service: keychainService, account: vaultAccount),
              let envelope = try? JSONDecoder().decode(VaultEnvelope.self, from: data) else {
            isLocked = false
            return
        }

        guard envelope.usesMasterPassword, let salt = envelope.salt else {
            reloadMetadata()
            return
        }

        guard let derivedKey = deriveKey(password: password, salt: salt, iterations: envelope.iterations) else {
            throw VaultError.encodingError
        }
        do {
            let items = try decryptPayload(envelope.ciphertext, using: derivedKey)
            self.activeMasterKey = derivedKey
            self.credentials = items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            self.isLocked = false
            touchActivity()
        } catch {
            throw VaultError.invalidMasterPassword
        }
    }

    /// Immediately locks the vault and wipes the key from RAM.
    func lock() {
        guard hasMasterPassword else { return }
        activeMasterKey = nil
        credentials = []
        isLocked = true
    }

    // MARK: - Master Password Management

    func setMasterPassword(_ newPassword: String) throws {
        guard !newPassword.isEmpty else { throw VaultError.emptyMasterPassword }
        if hasMasterPassword && isLocked { throw VaultError.locked }

        let salt = randomBytes(count: 32)
        let iterations = 210_000
        guard let newKey = deriveKey(password: newPassword, salt: salt, iterations: iterations) else {
            throw VaultError.encodingError
        }

        self.activeMasterKey = newKey
        self.hasMasterPassword = true
        self.isLocked = false
        touchActivity()

        try persist(salt: salt, iterations: iterations)
    }

    func removeMasterPassword(currentPassword: String) throws {
        if isLocked {
            try unlock(withMasterPassword: currentPassword)
        } else if hasMasterPassword {
            guard let data = readKeychainItem(service: keychainService, account: vaultAccount),
                  let envelope = try? JSONDecoder().decode(VaultEnvelope.self, from: data),
                  let salt = envelope.salt,
                  let checkKey = deriveKey(password: currentPassword, salt: salt, iterations: envelope.iterations) else {
                throw VaultError.invalidMasterPassword
            }
            _ = try decryptPayload(envelope.ciphertext, using: checkKey)
        }

        self.activeMasterKey = nil
        self.hasMasterPassword = false
        self.isLocked = false

        try persist(salt: nil, iterations: 210_000)
    }

    // MARK: - Credential CRUD Operations

    func credential(for id: UUID?) -> VaultCredential? {
        guard let id, !isLocked else { return nil }
        touchActivity()
        return credentials.first(where: { $0.id == id })
    }

    func upsert(_ item: VaultCredential) throws {
        guard !isLocked else { throw VaultError.locked }
        touchActivity()
        var updated = item
        updated.updatedAt = Date()

        if let idx = credentials.firstIndex(where: { $0.id == updated.id }) {
            credentials[idx] = updated
        } else {
            credentials.append(updated)
        }
        credentials.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        try saveCurrentState()
    }

    func delete(id: UUID) throws {
        guard !isLocked else { throw VaultError.locked }
        touchActivity()
        credentials.removeAll { $0.id == id }
        try saveCurrentState()
    }

    // MARK: - Prywatna kryptografia i Keychain

    private func saveCurrentState() throws {
        if hasMasterPassword {
            guard let existingData = readKeychainItem(service: keychainService, account: vaultAccount),
                  let existing = try? JSONDecoder().decode(VaultEnvelope.self, from: existingData),
                  let salt = existing.salt else {
                throw VaultError.locked
            }
            try persist(salt: salt, iterations: existing.iterations)
        } else {
            try persist(salt: nil, iterations: 210_000)
        }
    }

    private func wipeData(_ data: inout Data) {
        data.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress, !buf.isEmpty else { return }
            _ = memset_s(base, buf.count, 0, buf.count)
        }
        data = Data()
    }

    private func getOrCreateDeviceKey() -> SymmetricKey? {
        if let cached = cachedDeviceKey {
            return cached
        }
        if var existing = readKeychainItem(service: keychainService, account: deviceKeyAccount),
           existing.count == 32 {
            defer { wipeData(&existing) }
            let key = SymmetricKey(data: existing)
            cachedDeviceKey = key
            return key
        }
        var raw = randomBytes(count: 32)
        defer { wipeData(&raw) }
        guard (try? writeKeychainItem(service: keychainService, account: deviceKeyAccount, data: raw)) != nil else {
            return nil
        }
        let key = SymmetricKey(data: raw)
        cachedDeviceKey = key
        return key
    }

    private func persist(salt: Data?, iterations: Int) throws {
        var plainData = try JSONEncoder().encode(credentials)
        defer { wipeData(&plainData) }
        let encryptionKey: SymmetricKey

        if hasMasterPassword {
            guard let key = activeMasterKey else { throw VaultError.locked }
            encryptionKey = key
        } else {
            guard let deviceKey = getOrCreateDeviceKey() else { throw VaultError.encodingError }
            encryptionKey = deviceKey
        }

        let sealed = try AES.GCM.seal(plainData, using: encryptionKey)
        guard let combined = sealed.combined else { throw VaultError.encodingError }

        let envelope = VaultEnvelope(
            version: 2,
            usesMasterPassword: hasMasterPassword,
            salt: salt,
            iterations: iterations,
            ciphertext: combined
        )
        let encodedEnvelope = try JSONEncoder().encode(envelope)
        try writeKeychainItem(service: keychainService, account: vaultAccount, data: encodedEnvelope)
    }

    private func decryptPayload(_ ciphertext: Data, using key: SymmetricKey) throws -> [VaultCredential] {
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        var decrypted = try AES.GCM.open(box, using: key)
        defer { wipeData(&decrypted) }
        return try JSONDecoder().decode([VaultCredential].self, from: decrypted)
    }

    private func deriveKey(password: String, salt: Data, iterations: Int) -> SymmetricKey? {
        guard iterations > 0, iterations <= 10_000_000, !salt.isEmpty else { return nil }
        var derived = Data(count: 32)
        var passwordData = Data(password.utf8)
        defer {
            wipeData(&derived)
            wipeData(&passwordData)
        }
        let status = derived.withUnsafeMutableBytes { derivedBytes in
            salt.withUnsafeBytes { saltBytes in
                passwordData.withUnsafeBytes { passBytes in
                    CCKeyDerivationPBKDF(
                        CCPBKDFAlgorithm(kCCPBKDF2),
                        passBytes.bindMemory(to: Int8.self).baseAddress,
                        passwordData.count,
                        saltBytes.bindMemory(to: UInt8.self).baseAddress,
                        salt.count,
                        CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                        UInt32(iterations),
                        derivedBytes.bindMemory(to: UInt8.self).baseAddress,
                        32
                    )
                }
            }
        }
        guard status == kCCSuccess else { return nil }
        return SymmetricKey(data: derived)
    }

    private func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    private func readKeychainItem(service: String, account: String) -> Data? {
        for candidateService in [service, previousKeychainService] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: candidateService,
                kSecAttrAccount as String: account,
                kSecReturnData as String: true,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            var result: CFTypeRef?
            if SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
               let data = result as? Data {
                if candidateService != service {
                    if (try? writeKeychainItem(service: service, account: account, data: data)) != nil {
                        let cleanup: [String: Any] = [
                            kSecClass as String: kSecClassGenericPassword,
                            kSecAttrService as String: candidateService,
                            kSecAttrAccount as String: account
                        ]
                        SecItemDelete(cleanup as CFDictionary)
                    }
                }
                return data
            }
        }
        return nil
    }

    private func writeKeychainItem(service: String, account: String, data: Data) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updateStatus = SecItemUpdate(query as CFDictionary, attrs as CFDictionary)
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData as String] = data
            addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw VaultError.keychainFailure(addStatus)
            }
        } else if updateStatus != errSecSuccess {
            throw VaultError.keychainFailure(updateStatus)
        }
    }

    private func deleteKeychainItem(service: String, account: String) {
        for candidateService in [service, previousKeychainService] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: candidateService,
                kSecAttrAccount as String: account
            ]
            SecItemDelete(query as CFDictionary)
        }
    }
}

/// Cross-platform `CredentialVaultBackend` adapter backed by `VaultStore.shared`.
final class MacOSCredentialVaultBackend: CredentialVaultBackend {
    static let shared = MacOSCredentialVaultBackend()

    var isLocked: Bool {
        MainActor.assumeIsolated { VaultStore.shared.isLocked }
    }

    func credential(for id: UUID?) -> ResolvedVaultSecret? {
        guard let id else { return nil }
        return MainActor.assumeIsolated {
            guard !VaultStore.shared.isLocked,
                  let entry = VaultStore.shared.credential(for: id) else {
                return nil
            }
            return ResolvedVaultSecret(
                username: entry.username,
                domain: entry.domain,
                password: entry.password
            )
        }
    }
}
