// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import Security
import MRNGCore

/// Remembers a file's master password in the login keychain (with an Intune-safe
/// AES-256-GCM local vault fallback via `GhostSocketIntuneSafeSecretStore`), keyed by path.
///
/// Not UserDefaults: that is a plist in the user's Library, readable by anything running
/// as them — which would undo the point of setting a master password in the first place.
enum MasterPasswordStore {
    private static let service = "pl.aysman.GhostSocket.masterPassword"
    private static let secretStore = GhostSocketIntuneSafeSecretStore(serviceName: service)

    static func password(for fileURL: URL) throws -> String? {
        try secretStore.readSecret(account: fileURL.path)
    }

    static func save(_ password: String, for fileURL: URL) throws {
        try secretStore.saveSecret(password, account: fileURL.path)
    }

    /// Missing data is already the requested state and therefore succeeds.
    static func clear(for fileURL: URL) throws {
        try secretStore.deleteSecret(account: fileURL.path)
    }
}

/// Cross-platform `MasterPasswordStoreProtocol` adapter backed by `MasterPasswordStore`.
struct MacOSMasterPasswordStore: MasterPasswordStoreProtocol {
    func password(for fileURL: URL) throws -> String? {
        try MasterPasswordStore.password(for: fileURL)
    }

    func save(_ password: String, for fileURL: URL) throws {
        try MasterPasswordStore.save(password, for: fileURL)
    }

    func delete(for fileURL: URL) throws {
        try MasterPasswordStore.clear(for: fileURL)
    }
}
