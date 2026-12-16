import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Przechowalnia sekretów odporna na restrykcje polityk Intune / Keychain / Touch ID:
/// próbuje użyć Keychain, a przy jego niedostępności używa lokalnego magazynu AES-GCM.
/// Operacje fallbacku są fail-closed: uszkodzony lub nieczytelny Vault nigdy nie jest
/// traktowany jak pusty i nie może zostać po cichu nadpisany.
public final class GhostSocketIntuneSafeSecretStore {
    public enum BackendUsed: String, Sendable {
        case keychain
        case localEncryptedFallback
    }

    public struct SaveResult: Sendable {
        public let backend: BackendUsed
        public let fallbackReason: String?
    }

    public enum StoreError: LocalizedError {
        case vaultPreparationFailed(String)
        case unsafePermissions(URL, Int)
        case keychainFailure(OSStatus)
        case missingEncryptionKey
        case invalidEncryptionKey
        case unreadableFile(URL, String)
        case corruptedCiphertext
        case invalidPayload
        case encryptionFailed(String)
        case writeFailed(URL, String)

        public var errorDescription: String? {
            switch self {
            case .vaultPreparationFailed(let reason):
                return "Nie można przygotować katalogu Vault: \(reason)"
            case .unsafePermissions(let url, let permissions):
                return "Niebezpieczne uprawnienia \(String(permissions, radix: 8)) dla \(url.path)."
            case .keychainFailure(let status):
                let message = SecCopyErrorMessageString(status, nil) as String? ?? "nieznany błąd"
                return "Operacja Keychain dla klucza Vault nie powiodła się (\(status)): \(message)."
            case .missingEncryptionKey:
                return "Zaszyfrowany Vault istnieje, ale brakuje klucza szyfrowania."
            case .invalidEncryptionKey:
                return "Klucz szyfrowania Vault ma nieprawidłowy format."
            case .unreadableFile(let url, let reason):
                return "Nie można odczytać \(url.path): \(reason)"
            case .corruptedCiphertext:
                return "Zaszyfrowany Vault jest uszkodzony, zmodyfikowany albo klucz jest nieprawidłowy."
            case .invalidPayload:
                return "Odszyfrowany Vault ma nieprawidłowy format."
            case .encryptionFailed(let reason):
                return "Nie można zaszyfrować Vault: \(reason)"
            case .writeFailed(let url, let reason):
                return "Nie można bezpiecznie zapisać \(url.path): \(reason)"
            }
        }
    }

    private static let vaultKeyService = "pl.aysman.GhostSocket.vault"
    private static let vaultKeyAccount = "AES-GCM-256"

    private let serviceName: String
    private let vaultDirectoryURL: URL
    private let fallbackFileURL: URL
    /// Legacy key used only during verified migration to macOS Keychain.
    private let legacyMasterKeyURL: URL
    private let initializationError: Error?
    private let fallbackLock = NSLock()

    public init(serviceName: String = "pl.ghostsocket.secrets") {
        self.serviceName = serviceName
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first!
        let directory = appSupport.appendingPathComponent(
            "GhostSocket/Vault",
            isDirectory: true
        )
        self.vaultDirectoryURL = directory
        self.fallbackFileURL = directory.appendingPathComponent("secrets.enc")
        self.legacyMasterKeyURL = directory.appendingPathComponent("vault.key")

        do {
            try Self.prepareVaultDirectory(directory)
            self.initializationError = nil
        } catch {
            self.initializationError = error
        }
    }

    public func canUseBiometrics() -> Bool {
        let context = LAContext()
        var error: NSError?
        return context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &error
        )
    }

    public func authenticateWithBiometricsIfAvailable(
        reason: String
    ) async -> (authenticated: Bool, info: String) {
        let context = LAContext()
        var authError: NSError?
        guard context.canEvaluatePolicy(
            .deviceOwnerAuthenticationWithBiometrics,
            error: &authError
        ) else {
            return (
                false,
                "Biometria niedostępna lub zablokowana przez politykę systemu/Intune: "
                    + (authError?.localizedDescription ?? "brak")
            )
        }

        return await withCheckedContinuation { continuation in
            context.evaluatePolicy(
                .deviceOwnerAuthenticationWithBiometrics,
                localizedReason: reason
            ) { success, error in
                if success {
                    continuation.resume(returning: (true, "Potwierdzono biometrycznie."))
                } else {
                    continuation.resume(returning: (
                        false,
                        "Biometria odrzucona/niedostępna: "
                            + (error?.localizedDescription ?? "brak")
                    ))
                }
            }
        }
    }

    @discardableResult
    public func saveSecret(_ value: String, account: String) throws -> SaveResult {
        try checkInitialization()
        let data = Data(value.utf8)
        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(legacyQuery as CFDictionary)

        try saveToEncryptedFallback(data: data, account: account)
        return SaveResult(backend: .localEncryptedFallback, fallbackReason: nil)
    }

    public func readSecret(account: String) throws -> String? {
        try checkInitialization()
        if let fallbackData = try readFromEncryptedFallback(account: account) {
            return String(data: fallbackData, encoding: .utf8)
        }

        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        if SecItemCopyMatching(legacyQuery as CFDictionary, &item) == errSecSuccess,
           let data = item as? Data,
           let value = String(data: data, encoding: .utf8) {
            _ = try? saveSecret(value, account: account)
            return value
        }
        return nil
    }

    public func deleteSecret(account: String) throws {
        try checkInitialization()
        let legacyQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: serviceName,
            kSecAttrAccount as String: account
        ]
        let legacyStatus = SecItemDelete(legacyQuery as CFDictionary)
        let removedFromFallback = try deleteFromEncryptedFallback(account: account)
        if legacyStatus != errSecSuccess && legacyStatus != errSecItemNotFound && !removedFromFallback {
            throw StoreError.keychainFailure(legacyStatus)
        }
    }

    private func checkInitialization() throws {
        if let initializationError {
            throw initializationError
        }
        try Self.prepareVaultDirectory(vaultDirectoryURL)
    }

    private static func prepareVaultDirectory(_ directory: URL) throws {
        let fileManager = FileManager.default
        do {
            if !fileManager.fileExists(atPath: directory.path) {
                try fileManager.createDirectory(
                    at: directory,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
            }
            try ensureNotSymbolicLink(at: directory)
            try fileManager.setAttributes(
                [.posixPermissions: 0o700],
                ofItemAtPath: directory.path
            )
            try verifyPermissions(of: directory, expected: 0o700)
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.vaultPreparationFailed(error.localizedDescription)
        }
    }

    private static func ensureNotSymbolicLink(at url: URL) throws {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            throw StoreError.unreadableFile(url, error.localizedDescription)
        }
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            throw StoreError.unsafePermissions(url, -1)
        }
    }

    private static func verifyPermissions(of url: URL, expected: Int) throws {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        } catch {
            throw StoreError.unreadableFile(url, error.localizedDescription)
        }
        if attributes[.type] as? FileAttributeType == .typeSymbolicLink {
            throw StoreError.unsafePermissions(url, -1)
        }
        guard let number = attributes[.posixPermissions] as? NSNumber else {
            throw StoreError.unsafePermissions(url, -1)
        }
        let actual = number.intValue & 0o777
        guard actual == expected else {
            throw StoreError.unsafePermissions(url, actual)
        }
    }

    private func loadOrCreateVaultKey() throws -> SymmetricKey {
        let fileManager = FileManager.default

        if let keyData = try loadVaultKeyFromKeychain() {
            if fileManager.fileExists(atPath: legacyMasterKeyURL.path) {
                try removeVerifiedLegacyKey(matching: keyData)
            }
            return SymmetricKey(data: keyData)
        }

        if fileManager.fileExists(atPath: legacyMasterKeyURL.path) {
            return try migrateLegacyVaultKeyToKeychain()
        }

        guard !fileManager.fileExists(atPath: fallbackFileURL.path) else {
            throw StoreError.missingEncryptionKey
        }

        let key = SymmetricKey(size: .bits256)
        let raw = key.withUnsafeBytes { Data($0) }
        try storeVaultKeyInKeychain(raw)
        guard let verified = try loadVaultKeyFromKeychain(), verified == raw else {
            throw StoreError.keychainFailure(errSecDecode)
        }
        return SymmetricKey(data: verified)
    }

    private func loadVaultKeyFromKeychain() throws -> Data? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.vaultKeyService,
            kSecAttrAccount as String: Self.vaultKeyAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        switch status {
        case errSecSuccess:
            guard let data = result as? Data, data.count == 32 else {
                throw StoreError.invalidEncryptionKey
            }
            return data
        case errSecItemNotFound:
            return nil
        default:
            throw StoreError.keychainFailure(status)
        }
    }

    private func storeVaultKeyInKeychain(_ keyData: Data) throws {
        guard keyData.count == 32 else {
            throw StoreError.invalidEncryptionKey
        }

        let identity: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.vaultKeyService,
            kSecAttrAccount as String: Self.vaultKeyAccount
        ]
        let update: [String: Any] = [
            kSecValueData as String: keyData,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]

        let updateStatus = SecItemUpdate(identity as CFDictionary, update as CFDictionary)
        switch updateStatus {
        case errSecSuccess:
            return
        case errSecItemNotFound:
            var add = identity
            update.forEach { add[$0.key] = $0.value }
            let addStatus = SecItemAdd(add as CFDictionary, nil)
            guard addStatus == errSecSuccess else {
                throw StoreError.keychainFailure(addStatus)
            }
        default:
            throw StoreError.keychainFailure(updateStatus)
        }
    }

    private func migrateLegacyVaultKeyToKeychain() throws -> SymmetricKey {
        try Self.ensureNotSymbolicLink(at: legacyMasterKeyURL)
        let legacyData: Data
        do {
            legacyData = try Data(contentsOf: legacyMasterKeyURL, options: [.mappedIfSafe])
        } catch {
            throw StoreError.unreadableFile(legacyMasterKeyURL, error.localizedDescription)
        }
        guard legacyData.count == 32 else {
            throw StoreError.invalidEncryptionKey
        }

        // Validate the legacy key against the existing ciphertext before changing anything.
        try validateCiphertextIfPresent(using: legacyData)
        try storeVaultKeyInKeychain(legacyData)

        guard let verified = try loadVaultKeyFromKeychain(), verified == legacyData else {
            throw StoreError.keychainFailure(errSecDecode)
        }
        try validateCiphertextIfPresent(using: verified)

        do {
            try FileManager.default.removeItem(at: legacyMasterKeyURL)
        } catch {
            throw StoreError.writeFailed(legacyMasterKeyURL, error.localizedDescription)
        }
        return SymmetricKey(data: verified)
    }

    private func removeVerifiedLegacyKey(matching keychainData: Data) throws {
        try Self.ensureNotSymbolicLink(at: legacyMasterKeyURL)
        let legacyData: Data
        do {
            legacyData = try Data(contentsOf: legacyMasterKeyURL, options: [.mappedIfSafe])
        } catch {
            throw StoreError.unreadableFile(legacyMasterKeyURL, error.localizedDescription)
        }
        guard legacyData.count == 32 else {
            throw StoreError.invalidEncryptionKey
        }
        guard legacyData == keychainData else {
            throw StoreError.invalidEncryptionKey
        }
        try validateCiphertextIfPresent(using: keychainData)
        do {
            try FileManager.default.removeItem(at: legacyMasterKeyURL)
        } catch {
            throw StoreError.writeFailed(legacyMasterKeyURL, error.localizedDescription)
        }
    }

    private func validateCiphertextIfPresent(using keyData: Data) throws {
        guard FileManager.default.fileExists(atPath: fallbackFileURL.path) else {
            return
        }
        try Self.ensureNotSymbolicLink(at: fallbackFileURL)
        let encrypted: Data
        do {
            encrypted = try Data(contentsOf: fallbackFileURL, options: [.mappedIfSafe])
        } catch {
            throw StoreError.unreadableFile(fallbackFileURL, error.localizedDescription)
        }
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(combined: encrypted)
        } catch {
            throw StoreError.corruptedCiphertext
        }
        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(box, using: SymmetricKey(data: keyData))
        } catch {
            throw StoreError.corruptedCiphertext
        }
        do {
            _ = try JSONDecoder().decode([String: Data].self, from: plaintext)
        } catch {
            throw StoreError.invalidPayload
        }
    }

    private func loadMap() throws -> [String: Data] {
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: fallbackFileURL.path) else {
            return [:]
        }

        // Verify symlink status and permissions before reading file contents.
        try Self.ensureNotSymbolicLink(at: fallbackFileURL)
        try fileManager.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: fallbackFileURL.path
        )
        try Self.verifyPermissions(of: fallbackFileURL, expected: 0o600)

        let data: Data
        do {
            data = try Data(contentsOf: fallbackFileURL, options: [.mappedIfSafe])
        } catch {
            throw StoreError.unreadableFile(fallbackFileURL, error.localizedDescription)
        }

        let key = try loadOrCreateVaultKey()
        let box: AES.GCM.SealedBox
        do {
            box = try AES.GCM.SealedBox(combined: data)
        } catch {
            throw StoreError.corruptedCiphertext
        }

        let plaintext: Data
        do {
            plaintext = try AES.GCM.open(box, using: key)
        } catch {
            throw StoreError.corruptedCiphertext
        }

        do {
            return try JSONDecoder().decode([String: Data].self, from: plaintext)
        } catch {
            throw StoreError.invalidPayload
        }
    }

    private func saveMap(_ map: [String: Data]) throws {
        let plaintext: Data
        do {
            plaintext = try JSONEncoder().encode(map)
        } catch {
            throw StoreError.invalidPayload
        }

        let key = try loadOrCreateVaultKey()
        let combined: Data
        do {
            let sealed = try AES.GCM.seal(plaintext, using: key)
            guard let data = sealed.combined else {
                throw StoreError.encryptionFailed("CryptoKit nie zwrócił połączonego szyfrogramu.")
            }
            combined = data
        } catch let error as StoreError {
            throw error
        } catch {
            throw StoreError.encryptionFailed(error.localizedDescription)
        }

        try atomicWrite(combined, to: fallbackFileURL)
    }

    private func saveToEncryptedFallback(data: Data, account: String) throws {
        try fallbackLock.withLock {
            var map = try loadMap()
            map[account] = data
            try saveMap(map)
        }
    }

    private func readFromEncryptedFallback(account: String) throws -> Data? {
        try fallbackLock.withLock {
            try loadMap()[account]
        }
    }

    private func deleteFromEncryptedFallback(account: String) throws -> Bool {
        try fallbackLock.withLock {
            guard FileManager.default.fileExists(atPath: fallbackFileURL.path) else {
                return false
            }
            var map = try loadMap()
            let existed = map.removeValue(forKey: account) != nil
            if existed {
                try saveMap(map)
            }
            return existed
        }
    }

    private func atomicWrite(_ data: Data, to destination: URL) throws {
        let dir = destination.deletingLastPathComponent()
        let tempURL = dir.appendingPathComponent(".\(destination.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            let created = FileManager.default.createFile(
                atPath: tempURL.path,
                contents: data,
                attributes: [.posixPermissions: 0o600]
            )
            guard created else {
                throw StoreError.writeFailed(destination, "Nie udało się utworzyć pliku tymczasowego z uprawnieniami 0600.")
            }
            try Self.verifyPermissions(of: tempURL, expected: 0o600)
            if FileManager.default.fileExists(atPath: destination.path) {
                _ = try FileManager.default.replaceItemAt(destination, withItemAt: tempURL)
            } else {
                try FileManager.default.moveItem(at: tempURL, to: destination)
            }
            try Self.verifyPermissions(of: destination, expected: 0o600)
        } catch let error as StoreError {
            try? FileManager.default.removeItem(at: tempURL)
            throw error
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            throw StoreError.writeFailed(destination, error.localizedDescription)
        }
    }
}
