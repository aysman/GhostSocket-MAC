// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import MRNGCore

/// Encapsulates ConfCons document serialization, folder graph validation, backups,
/// and credential decryption/encryption operations.
@MainActor
enum DocumentStore {

    /// Builds an empty ConfCons (mRemoteNG 2.6, default passphrase) and writes it to disk.
    /// Returns nil on success, or a localized message describing why it failed.
    static func writeEmptyDocument(to url: URL) -> String? {
        let iterations = 1000
        guard let protectedEnc = MRNGCrypto.encrypt(
            plaintext: "ThisIsNotProtected",
            password: MRNGCrypto.defaultPassword,
            iterations: iterations) else {
            return String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
        }
        let blank = ConfCons(
            encryptionEngine: "AES",
            blockCipherMode: "GCM",
            kdfIterations: iterations,
            fullFileEncryption: false,
            protected: protectedEnc,
            confVersion: "2.6",
            roots: []
        )
        do {
            guard let xml = ConfConsSerializer.serialize(blank) else {
                return String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
            }
            try xml.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return nil
        } catch {
            return String(format: t("Error.SaveFailed"), error.localizedDescription)
        }
    }

    /// Serializes and writes a ConfCons document atomically with 0600 permissions after backing up the previous file.
    static func save(doc: ConfCons, to url: URL, masterPassword: String, backupKeepCount: Int) -> String? {
        guard let xml = ConfConsSerializer.serialize(doc, password: masterPassword) else {
            return String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
        }
        BackupManager.backUp(url, keepCount: backupKeepCount)
        do {
            try xml.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return nil
        } catch {
            return String(format: t("Error.SaveFailed"), error.localizedDescription)
        }
    }

    /// Validates the container hierarchy using `GhostSocketFolderGraphValidator` to reject
    /// duplicate folder IDs, missing parents, self-parents, or parent cycles.
    static func validateFolderGraph(roots: [MRNGNode]) throws {
        var containers: [MRNGNode] = []
        var visited = Set<ObjectIdentifier>()
        var stack = roots.reversed().map { $0 }
        while let current = stack.popLast() {
            let oid = ObjectIdentifier(current)
            guard visited.insert(oid).inserted else { continue }
            if current.isContainer {
                containers.append(current)
            }
            for child in current.children.reversed() {
                stack.append(child)
            }
        }
        guard !containers.isEmpty else { return }

        var idMap: [String: UUID] = [:]
        func uuid(for rawId: String) -> UUID {
            if let existing = idMap[rawId] { return existing }
            let mapped = UUID(uuidString: rawId) ?? UUID()
            idMap[rawId] = mapped
            return mapped
        }

        let folderNodes = containers.map { folder in
            let folderUUID = uuid(for: folder.id)
            let parentUUID: UUID?
            if let parent = folder.parent, parent.isContainer {
                parentUUID = uuid(for: parent.id)
            } else {
                parentUUID = nil
            }
            return GhostSocketFolderNode(
                id: folderUUID,
                parentId: parentUUID,
                name: folder.name
            )
        }
        try GhostSocketFolderGraphValidator.validate(folderNodes)
    }

    static func decrypt(_ enc: String, doc: ConfCons?, masterPassword: String) -> String {
        guard !enc.isEmpty, let doc else { return "" }
        return MRNGCrypto.decrypt(base64: enc, password: masterPassword, iterations: doc.kdfIterations) ?? ""
    }

    static func encrypt(_ plaintext: String, doc: ConfCons?, masterPassword: String) -> String? {
        guard let doc, !plaintext.isEmpty else { return nil }
        return MRNGCrypto.encrypt(plaintext: plaintext, password: masterPassword, iterations: doc.kdfIterations)
    }

    static func decryptedPassword(for node: MRNGNode, doc: ConfCons?, masterPassword: String) -> String {
        let vaultID = node.credentialID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vaultID.isEmpty {
            return node.resolvedVaultCredential?.password ?? ""
        }
        return decrypt(node.encryptedPassword, doc: doc, masterPassword: masterPassword)
    }

    static func decryptedGatewayPassword(for node: MRNGNode, doc: ConfCons?, masterPassword: String) -> String {
        let vaultID = node.credentialID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vaultID.isEmpty {
            return node.resolvedVaultCredential?.password ?? ""
        }
        return decrypt(node.gatewayEncryptedPassword, doc: doc, masterPassword: masterPassword)
    }

    static func decryptedOOBPassword(for node: MRNGNode, doc: ConfCons?, masterPassword: String) -> String {
        let vaultID = node.oobCredentialID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vaultID.isEmpty {
            return node.resolvedOOBVaultCredential?.password ?? ""
        }
        return decrypt(node.oobEncryptedPassword, doc: doc, masterPassword: masterPassword)
    }
}
