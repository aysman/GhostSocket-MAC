// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import MRNGCore

extension SSHArgumentValidator {
    static func validateSession(_ session: Session) -> String? {
        validateTarget(
            hostname: session.node.hostname,
            username: session.node.username,
            jumpSpecs: session.hops.map(\.spec)
        )
    }
}

/// Caches per-target SSH transport mode decisions (e.g. DSCP/TOS fallback) in UserDefaults
/// with a 24-hour TTL and an upper bound of 50 entries.
enum SSHTransportResolver {
    private struct CachedDecision: Codable {
        let mode: SSHTransportMode
        let savedAt: Date
    }

    private static let cachePrefix = "sshTransportMode."
    private static let cacheLifetime: TimeInterval = 24 * 60 * 60
    private static let maxCacheEntries = 50

    /// Returns a valid cached transport mode without opening a second pre-flight SSH connection.
    static func cachedMode(for key: String) -> SSHTransportMode? {
        pruneExpiredEntries()
        let defaultsKey = cachePrefix + key
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let cached = try? JSONDecoder().decode(CachedDecision.self, from: data),
              Date().timeIntervalSince(cached.savedAt) < cacheLifetime else {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
            return nil
        }
        return cached.mode
    }

    static func save(_ mode: SSHTransportMode, for key: String) {
        pruneExpiredEntries()
        let value = CachedDecision(mode: mode, savedAt: Date())
        guard let data = try? JSONEncoder().encode(value) else { return }
        UserDefaults.standard.set(data, forKey: cachePrefix + key)
    }

    /// Removes expired or invalid transport cache entries and enforces an upper bound.
    private static func pruneExpiredEntries() {
        let defaults = UserDefaults.standard
        let now = Date()
        var validEntries: [(key: String, savedAt: Date)] = []

        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(cachePrefix) {
            guard let data = defaults.data(forKey: key),
                  let cached = try? JSONDecoder().decode(CachedDecision.self, from: data),
                  now.timeIntervalSince(cached.savedAt) < cacheLifetime else {
                defaults.removeObject(forKey: key)
                continue
            }
            validEntries.append((key: key, savedAt: cached.savedAt))
        }

        if validEntries.count > maxCacheEntries {
            let overflow = validEntries.sorted { $0.savedAt < $1.savedAt }.prefix(validEntries.count - maxCacheEntries)
            for entry in overflow {
                defaults.removeObject(forKey: entry.key)
            }
        }
    }
}

/// Builds executable launch specifications for SSH, Telnet, SFTP, and external terminal tools.
enum SSHLauncher {
    struct Launch {
        let executable: String
        let args: [String]
        var environment: [String]? = nil
        var afterSpawn: () -> Void = {}
    }

    static func command(
        for session: Session,
        transportMode: SSHTransportMode = .system
    ) -> Launch {
        let node = session.node
        let hops = session.hops.map(\.spec)

        switch session.kind {
        case .ssh:
            let spec = TerminalCommandBuilder.sshCommand(
                hostname: node.hostname,
                port: node.port,
                username: node.username,
                hasPassword: !session.password.isEmpty,
                identityFile: node.sshKeyPath.isEmpty ? nil : node.sshKeyPath,
                jumpSpecs: hops,
                knownHostsPath: appKnownHostsPath(),
                transportMode: transportMode
            )
            return Launch(executable: "/usr/bin/\(spec.executableName)", args: spec.arguments)

        case .telnet:
            let spec = TerminalCommandBuilder.telnetCommand(hostname: node.hostname, port: node.port)
            let telnetCandidates = ["/opt/homebrew/bin/telnet", "/usr/local/bin/telnet", "/usr/bin/telnet"]
            if let telnetPath = telnetCandidates.first(where: { FileManager.default.isExecutableFile(atPath: $0) }) {
                return Launch(executable: telnetPath, args: spec.arguments)
            }
            return Launch(executable: "/usr/bin/nc", args: [node.hostname, "\(node.port)"])

        case .sftp:
            let spec = TerminalCommandBuilder.sftpCommand(
                hostname: node.hostname,
                port: node.port,
                username: node.username,
                identityFile: node.sshKeyPath.isEmpty ? nil : node.sshKeyPath,
                jumpSpecs: hops,
                knownHostsPath: appKnownHostsPath(),
                transportMode: transportMode
            )
            return Launch(executable: "/usr/bin/\(spec.executableName)", args: spec.arguments)

        case .externalTool:
            return Launch(
                executable: "/bin/sh",
                args: ["-lc", session.command ?? "echo 'no command'"],
                environment: MacroExpander.sanitizedEnvironment().sorted(by: { $0.key < $1.key }).map { "\($0.key)=\($0.value)" }
            )

        default:
            return Launch(
                executable: "/bin/echo",
                args: ["Protocol not implemented in the terminal."]
            )
        }
    }

    static func transportCacheKey(for session: Session) -> String {
        let node = session.node
        return TerminalCommandBuilder.transportCacheKey(
            protocolLabel: "\(session.kind)",
            hostname: node.hostname,
            port: node.port,
            username: node.username,
            jumpSpecs: session.hops.map(\.spec)
        )
    }

    static func jumpArgs(_ session: Session) -> [String] {
        TerminalCommandBuilder.jumpArguments(for: session.hops.map(\.spec))
    }

    static func appKnownHostsPath() -> String {
        let fm = FileManager.default
        let base =
            (
                fm.urls(
                    for: .applicationSupportDirectory,
                    in: .userDomainMask
                ).first
                ?? URL(fileURLWithPath: NSHomeDirectory())
            )
            .appendingPathComponent(
                "GhostSocket",
                isDirectory: true
            )

        try? fm.createDirectory(
            at: base,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: base.path)

        let khURL = base.appendingPathComponent("known_hosts")
        if fm.fileExists(atPath: khURL.path) {
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: khURL.path)
        }
        return khURL.path
    }
}
