// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
#if canImport(CommonCrypto)
import CommonCrypto
#endif
#if canImport(Security)
import Security
#endif

/// Reimplementation of mRemoteNG's encryption scheme
/// (EncryptionEngine="AES", BlockCipherMode="GCM").
/// Blob layout (after base64-decode): [salt 16B][nonce 16B][ciphertext ...][tag 16B].
/// Key: PBKDF2-HMAC-SHA1(password, salt, iterations) -> 32B. AAD = salt.
public enum MRNGCrypto {
    /// Default passphrase used by mRemoteNG when the user has not set a custom one.
    public static let defaultPassword = "mR3m"

    public static func pbkdf2SHA1(password: String, salt: Data, iterations: Int, keyLength: Int) -> Data {
        guard iterations > 0, iterations <= 10_000_000, keyLength > 0, !salt.isEmpty else {
            return Data()
        }
        #if canImport(CommonCrypto)
        var derived = Data(count: keyLength)
        let pwBytes = Array(password.utf8)
        let saltBytes = [UInt8](salt)
        let status = derived.withUnsafeMutableBytes { (out: UnsafeMutableRawBufferPointer) -> Int32 in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                pwBytes.map { Int8(bitPattern: $0) }, pwBytes.count,
                saltBytes, saltBytes.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA1),
                UInt32(iterations),
                out.bindMemory(to: UInt8.self).baseAddress, keyLength)
        }
        guard status == kCCSuccess else { return Data() }
        return derived
        #else
        // RFC 2898 PBKDF2-HMAC-SHA1 dla Linuxa i Windowsa (swift-crypto)
        let passwordKey = SymmetricKey(data: Data(password.utf8))
        let hashLen = 20
        let blockCount = (keyLength + hashLen - 1) / hashLen
        var derived = Data()
        derived.reserveCapacity(blockCount * hashLen)
        for blockIndex in 1...blockCount {
            var blockSalt = salt
            var beIndex = UInt32(blockIndex).bigEndian
            withUnsafeBytes(of: &beIndex) { blockSalt.append(contentsOf: $0) }
            var u = Data(HMAC<Insecure.SHA1>.authenticationCode(for: blockSalt, using: passwordKey))
            var t = [UInt8](u)
            if iterations > 1 {
                for _ in 2...iterations {
                    u = Data(HMAC<Insecure.SHA1>.authenticationCode(for: u, using: passwordKey))
                    let uBytes = [UInt8](u)
                    for i in 0..<hashLen {
                        t[i] ^= uBytes[i]
                    }
                }
            }
            derived.append(contentsOf: t)
        }
        return derived.prefix(keyLength)
        #endif
    }

    /// Decrypt a base64-encoded encrypted field. Returns nil if the password is
    /// wrong (GCM tag mismatch) or the blob is malformed.
    public static func decrypt(base64: String, password: String, iterations: Int) -> String? {
        guard let blob = Data(base64Encoded: base64), blob.count > 16 + 16 + 16 else { return nil }
        let salt = blob.prefix(16)
        let nonce = blob.subdata(in: 16..<32)
        let body = blob.subdata(in: 32..<blob.count)
        let tag = body.suffix(16)
        let ciphertext = body.prefix(body.count - 16)

        var key = pbkdf2SHA1(password: password, salt: Data(salt), iterations: iterations, keyLength: 32)
        defer { wipe(&key) }
        guard key.count == 32 else { return nil }
        do {
            let gcmNonce = try AES.GCM.Nonce(data: nonce)
            let box = try AES.GCM.SealedBox(nonce: gcmNonce, ciphertext: ciphertext, tag: tag)
            var plain = try AES.GCM.open(box, using: SymmetricKey(data: key), authenticating: Data(salt))
            defer { wipe(&plain) }
            return String(data: plain, encoding: .utf8)
        } catch {
            return nil
        }
    }

    /// Marker plaintexts mRemoteNG seals into the root `Protected` attribute. It writes
    /// "ThisIsProtected" when a custom master password is set and "ThisIsNotProtected"
    /// when the file still uses the default one (XmlRootNodeSerializer.cs), so writing the
    /// wrong one produces a file mRemoteNG no longer treats correctly.
    public static let protectedMarker = "ThisIsProtected"
    public static let unprotectedMarker = "ThisIsNotProtected"

    /// Build the root `Protected` blob for a master password, picking the marker the same
    /// way mRemoteNG does. Nil if the encryption itself failed; see `encrypt`.
    public static func makeProtected(password: String, iterations: Int) -> String? {
        let marker = password == defaultPassword ? unprotectedMarker : protectedMarker
        return encrypt(plaintext: marker, password: password, iterations: iterations)
    }

    /// Checks whether a password successfully decrypts the root `Protected` attribute.
    public static func passwordIsCorrect(protectedBase64: String, password: String, iterations: Int) -> Bool {
        return decrypt(base64: protectedBase64, password: password, iterations: iterations) != nil
    }

    /// Encrypt a string in the mRemoteNG format (read back by mRemoteNG itself):
    /// [salt 16B][nonce 16B][ciphertext][tag 16B] -> base64. AAD = salt.
    ///
    /// Nil on failure. With fixed-size salt, nonce and key there is no input that makes
    /// CryptoKit throw here, so this is a formality — but the alternative, returning "",
    /// is indistinguishable from "no password" and callers would happily store that over
    /// a real one. A password is not something to lose quietly.
    public static func encrypt(plaintext: String, password: String, iterations: Int) -> String? {
        let salt = randomBytes(16)
        let nonce = randomBytes(16)
        var key = pbkdf2SHA1(password: password, salt: salt, iterations: iterations, keyLength: 32)
        defer { wipe(&key) }
        guard key.count == 32 else { return nil }
        do {
            let gcmNonce = try AES.GCM.Nonce(data: nonce)
            var plainBytes = Data(plaintext.utf8)
            defer { wipe(&plainBytes) }
            let sealed = try AES.GCM.seal(plainBytes, using: SymmetricKey(data: key),
                                          nonce: gcmNonce, authenticating: salt)
            var out = Data()
            out.append(salt)
            out.append(nonce)
            out.append(sealed.ciphertext)
            out.append(sealed.tag)
            return out.base64EncodedString()
        } catch {
            return nil
        }
    }

    private static func wipe(_ data: inout Data) {
        data.withUnsafeMutableBytes { buf in
            guard let base = buf.baseAddress, !buf.isEmpty else { return }
            #if canImport(Darwin)
            _ = memset_s(base, buf.count, 0, buf.count)
            #else
            buf.initializeMemory(as: UInt8.self, repeating: 0)
            #endif
        }
        data = Data()
    }

    private static func randomBytes(_ count: Int) -> Data {
        #if canImport(Security)
        var bytes = [UInt8](repeating: 0, count: count)
        if SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess {
            return Data(bytes)
        }
        #endif
        var g = SystemRandomNumberGenerator()
        return Data((0..<count).map { _ in UInt8.random(in: UInt8.min...UInt8.max, using: &g) })
    }
}
