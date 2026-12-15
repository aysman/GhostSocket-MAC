import CommonCrypto
import Foundation
import MRNGCore
import CryptoKit
import Security
import LocalAuthentication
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

/// Encrypted envelope persisted in the macOS Keychain / Intune-safe store.
private struct VaultEnvelope: Codable {
    var version: Int = 1
    var usesMasterPassword: Bool
    var salt: Data?               // 32 bytes for PBKDF2 (when usesMasterPassword == true)
    var iterations: Int = 210_000
    var ciphertext: Data          // AES.GCM.SealedBox.combined or plain JSON (when no Master Password is set)
}

enum VaultError: LocalizedError {
    case locked
    case invalidMasterPassword
    case emptyMasterPassword
    case keychainFailure(OSStatus)
    case biometricsFailed(String)
    case encodingError

    var errorDescription: String? {
        switch self {
        case .locked:
            return "Magazyn haseł jest zablokowany. Odblokuj go hasłem głównym lub Touch ID."
        case .invalidMasterPassword:
            return "Nieprawidłowe hasło główne magazynu."
        case .emptyMasterPassword:
            return "Hasło główne nie może być puste."
        case .keychainFailure(let status):
            return "Błąd systemowego Pęku kluczy (OSStatus: \(status))."
        case .biometricsFailed(let msg):
            return "Uwierzytelnianie biometryczne nie powiodło się: \(msg)"
        case .encodingError:
            return "Błąd kodowania lub dekodowania danych magazynu."
        }
    }
}

/// Central credential vault (MobaXterm-style Credential Vault) backed by macOS Keychain + AES-GCM + Touch ID.
@MainActor
final class VaultStore: ObservableObject {
    static let shared = VaultStore()

    private let keychainService = "pl.aysman.GhostSocket.vault"
    private let previousKeychainService = "pl.aysman.GhostSocket.credential-vault"
    private let vaultAccount = "master-vault-v1"
    private let biometricKeyAccount = "vault-biometric-wrapped-key-v1"

    @Published private(set) var credentials: [VaultCredential] = []
    @Published private(set) var isLocked: Bool = false
    @Published private(set) var hasMasterPassword: Bool = false
    @Published private(set) var isBiometricsEnabled: Bool = false

    private var activeMasterKey: SymmetricKey?

    private init() {
        reloadMetadata()
    }

    // MARK: - State & Initialization

    func reloadMetadata() {
        guard let data = readKeychainItem(service: keychainService, account: vaultAccount),
              let envelope = try? JSONDecoder().decode(VaultEnvelope.self, from: data) else {
            // Empty vault (first launch)
            hasMasterPassword = false
            isLocked = false
            credentials = []
            isBiometricsEnabled = false
            return
        }

        hasMasterPassword = envelope.usesMasterPassword
        isBiometricsEnabled = keyExistsInKeychain(service: keychainService, account: biometricKeyAccount)

        if !envelope.usesMasterPassword {
            if let decoded = try? JSONDecoder().decode([VaultCredential].self, from: envelope.ciphertext) {
                credentials = decoded.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
                isLocked = false
            } else {
                credentials = []
                isLocked = true
            }
        } else if let key = activeMasterKey,
                  let decrypted = try? decryptPayload(envelope.ciphertext, using: key) {
            credentials = decrypted.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            isLocked = false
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

        let derivedKey = deriveKey(password: password, salt: salt, iterations: envelope.iterations)
        do {
            let items = try decryptPayload(envelope.ciphertext, using: derivedKey)
            self.activeMasterKey = derivedKey
            self.credentials = items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            self.isLocked = false
        } catch {
            throw VaultError.invalidMasterPassword
        }
    }

    /// Unlocks the vault via Touch ID / macOS system password (when biometrics are enabled for the Master Password).
    func unlockWithBiometrics() async throws {
        guard hasMasterPassword else {
            isLocked = false
            return
        }

        let context = LAContext()
        context.localizedCancelTitle = "Użyj hasła głównego"
        var authError: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &authError) else {
            throw VaultError.biometricsFailed(authError?.localizedDescription ?? "Touch ID niedostępne")
        }

        let success = try await context.evaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            localizedReason: "Odblokuj magazyn haseł GhostSocket"
        )
        guard success else {
            throw VaultError.biometricsFailed("Anulowano uwierzytelnianie")
        }

        guard let keyData = readKeychainItem(service: keychainService, account: biometricKeyAccount, prompt: "Odblokuj magazyn haseł GhostSocket"),
              let data = readKeychainItem(service: keychainService, account: vaultAccount),
              let envelope = try? JSONDecoder().decode(VaultEnvelope.self, from: data) else {
            throw VaultError.biometricsFailed("Brak zapisanego klucza biometrycznego")
        }

        let key = SymmetricKey(data: keyData)
        let items = try decryptPayload(envelope.ciphertext, using: key)
        self.activeMasterKey = key
        self.credentials = items.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        self.isLocked = false
    }

    /// Immediately locks the vault and wipes the key from RAM.
    func lock() {
        guard hasMasterPassword else { return }
        activeMasterKey = nil
        credentials = []
        isLocked = true
    }

    // MARK: - Master Password & Touch ID Management

    func setMasterPassword(_ newPassword: String, enableBiometrics: Bool) throws {
        guard !newPassword.isEmpty else { throw VaultError.emptyMasterPassword }
        if hasMasterPassword && isLocked { throw VaultError.locked }

        let salt = randomBytes(count: 32)
        let iterations = 210_000
        let newKey = deriveKey(password: newPassword, salt: salt, iterations: iterations)

        self.activeMasterKey = newKey
        self.hasMasterPassword = true
        self.isLocked = false

        try persist(salt: salt, iterations: iterations)
        try setBiometricsEnabled(enableBiometrics)
    }

    func removeMasterPassword(currentPassword: String) throws {
        if isLocked {
            try unlock(withMasterPassword: currentPassword)
        } else if hasMasterPassword {
            // Verify current password before removing protection
            guard let data = readKeychainItem(service: keychainService, account: vaultAccount),
                  let envelope = try? JSONDecoder().decode(VaultEnvelope.self, from: data),
                  let salt = envelope.salt else { return }
            let checkKey = deriveKey(password: currentPassword, salt: salt, iterations: envelope.iterations)
            _ = try decryptPayload(envelope.ciphertext, using: checkKey)
        }

        self.activeMasterKey = nil
        self.hasMasterPassword = false
        self.isLocked = false
        deleteKeychainItem(service: keychainService, account: biometricKeyAccount)
        self.isBiometricsEnabled = false

        try persist(salt: nil, iterations: 210_000)
    }

    func setBiometricsEnabled(_ enabled: Bool) throws {
        if enabled {
            guard hasMasterPassword, let key = activeMasterKey else {
                throw VaultError.locked
            }
            let rawKey = key.withUnsafeBytes { Data($0) }
            try writeKeychainItem(service: keychainService, account: biometricKeyAccount, data: rawKey, requireTouchID: true)
            isBiometricsEnabled = true
        } else {
            deleteKeychainItem(service: keychainService, account: biometricKeyAccount)
            isBiometricsEnabled = false
        }
    }

    // MARK: - Credential CRUD Operations

    func credential(for id: UUID?) -> VaultCredential? {
        guard let id else { return nil }
        return credentials.first(where: { $0.id == id })
    }

    func upsert(_ item: VaultCredential) throws {
        guard !isLocked else { throw VaultError.locked }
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

    private func persist(salt: Data?, iterations: Int) throws {
        let plainData = try JSONEncoder().encode(credentials)
        let payload: Data

        if hasMasterPassword {
            guard let key = activeMasterKey else { throw VaultError.locked }
            let sealed = try AES.GCM.seal(plainData, using: key)
            guard let combined = sealed.combined else { throw VaultError.encodingError }
            payload = combined
        } else {
            payload = plainData
        }

        let envelope = VaultEnvelope(
            version: 1,
            usesMasterPassword: hasMasterPassword,
            salt: salt,
            iterations: iterations,
            ciphertext: payload
        )
        let encodedEnvelope = try JSONEncoder().encode(envelope)
        try writeKeychainItem(service: keychainService, account: vaultAccount, data: encodedEnvelope)
    }

    private func decryptPayload(_ ciphertext: Data, using key: SymmetricKey) throws -> [VaultCredential] {
        let box = try AES.GCM.SealedBox(combined: ciphertext)
        let decrypted = try AES.GCM.open(box, using: key)
        return try JSONDecoder().decode([VaultCredential].self, from: decrypted)
    }

    private func deriveKey(password: String, salt: Data, iterations: Int) -> SymmetricKey {
        // PBKDF2-HMAC-SHA256 using CommonCrypto
        var derived = Data(count: 32)
        let passwordData = Data(password.utf8)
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
        precondition(status == kCCSuccess, "PBKDF2 derivation failed")
        return SymmetricKey(data: derived)
    }

    private func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        _ = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        return Data(bytes)
    }

    private func readKeychainItem(service: String, account: String, prompt: String? = nil) -> Data? {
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
                    try? writeKeychainItem(service: service, account: account, data: data)
                    let cleanup: [String: Any] = [
                        kSecClass as String: kSecClassGenericPassword,
                        kSecAttrService as String: candidateService,
                        kSecAttrAccount as String: account
                    ]
                    SecItemDelete(cleanup as CFDictionary)
                }
                return data
            }
        }
        return nil
    }

    private func keyExistsInKeychain(service: String, account: String) -> Bool {
        for candidateService in [service, previousKeychainService] {
            let query: [String: Any] = [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: candidateService,
                kSecAttrAccount as String: account,
                kSecReturnAttributes as String: false,
                kSecMatchLimit as String: kSecMatchLimitOne
            ]
            if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
                return true
            }
        }
        return false
    }

    private func writeKeychainItem(service: String, account: String, data: Data, requireTouchID: Bool = false) throws {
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
