// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Resolved credentials retrieved from the platform vault (Keychain/Secure Enclave, libsecret, DPAPI).
public struct ResolvedVaultSecret: Sendable, Equatable {
    public let username: String
    public let domain: String
    public let password: String

    public init(username: String, domain: String, password: String) {
        self.username = username
        self.domain = domain
        self.password = password
    }
}

/// Cross-platform contract for the credential vault.
public protocol CredentialVaultBackend: AnyObject {
    var isLocked: Bool { get }
    func credential(for id: UUID?) -> ResolvedVaultSecret?
}

/// Cross-platform contract for storing connection file master passwords.
public protocol MasterPasswordStoreProtocol {
    func password(for fileURL: URL) throws -> String?
    func save(_ password: String, for fileURL: URL) throws
    func delete(for fileURL: URL) throws
}

/// Cross-platform contract for the trusted certificate fingerprint store (TOFU).
public protocol CertificateTrustStore: AnyObject {
    func trustedFingerprint(forHost host: String, port: Int) -> String?
    func trustFingerprint(_ fingerprint: String, forHost host: String, port: Int)
    func removeTrustedFingerprint(forHost host: String, port: Int)
}
