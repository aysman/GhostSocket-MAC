// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Validates SSH/SFTP target components and jump hops against option injection (`-oProxyCommand=...`)
/// and whitespace/control character smuggling.
public enum SSHArgumentValidator {
    public static func validateComponent(_ value: String, label: String) -> String? {
        guard !value.isEmpty else { return nil }
        if value.hasPrefix("-") {
            return "Blocked \(label): cannot start with '-' (SSH option injection protection)."
        }
        for scalar in value.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar) {
                return "Blocked \(label): contains whitespace or control characters."
            }
        }
        return nil
    }

    public static func validateTarget(hostname: String, username: String, jumpSpecs: [String]) -> String? {
        if hostname.isEmpty {
            return "Missing target hostname."
        }
        if let err = validateComponent(hostname, label: "hostname") { return err }
        if let err = validateComponent(username, label: "username") { return err }
        for spec in jumpSpecs {
            if let err = validateComponent(spec, label: "jump host") { return err }
            if spec.contains(",") {
                return "Blocked jump host: cannot contain ','."
            }
        }
        return nil
    }
}

/// Cross-platform terminal prompt classifier for interactive SSH, Telnet, and two-stage OOB serial consoles.
public enum TerminalPromptDetector {
    public static func extractLastLine(from tail: String) -> String {
        tail.components(separatedBy: .newlines).last?.trimmingCharacters(in: .whitespaces) ?? tail
    }

    public static func isShellPrompt(tail: String, lastLine: String) -> Bool {
        tail.contains("Last login:") || lastLine.hasSuffix("$") || lastLine.hasSuffix("#") || lastLine.hasSuffix(">")
    }

    public static func isReturnToStartPrompt(lowerLastLine: String) -> Bool {
        lowerLastLine.contains("press return to get started") ||
            lowerLastLine.contains("press enter to continue")
    }

    public static func isAuthenticationFailure(lowerLastLine: String) -> Bool {
        lowerLastLine.contains("permission denied") ||
            lowerLastLine.contains("authentication failed")
    }

    public static func isUsernamePrompt(lastLine: String, lowerLastLine: String) -> Bool {
        guard lastLine.count <= 120 else { return false }
        return lowerLastLine == "username:" ||
            lowerLastLine == "login:" ||
            lowerLastLine == "login as:" ||
            lowerLastLine == "user:" ||
            lowerLastLine == "user name:" ||
            lowerLastLine.hasSuffix(" username:") ||
            lowerLastLine.hasSuffix(" login:") ||
            lowerLastLine.hasSuffix(" login as:") ||
            lowerLastLine.hasSuffix(" user:")
    }

    public static func isPasswordPrompt(lastLine: String, lowerLastLine: String) -> Bool {
        guard lastLine.count <= 120, !lowerLastLine.contains("passphrase") else { return false }
        return lowerLastLine == "password:" ||
            lowerLastLine == "passcode:" ||
            lowerLastLine.hasSuffix("'s password:") ||
            lowerLastLine.hasSuffix(" password:") ||
            lowerLastLine.hasSuffix(" passcode:")
    }
}

/// Controls OpenSSH IPQoS/DSCP behavior when troubleshooting stalled key exchanges.
public enum SSHTransportMode: String, Codable, Sendable {
    case system
    case ipQoSDisabled
}

/// Platform-neutral command specification for terminal sessions (`ssh`, `sftp`, `telnet`, external tools).
public struct TerminalCommandSpec: Sendable, Equatable {
    public let executableName: String
    public let arguments: [String]

    public init(executableName: String, arguments: [String]) {
        self.executableName = executableName
        self.arguments = arguments
    }
}

/// Builds OpenSSH, SFTP, Telnet, and transport-probe CLI arguments without UI dependencies.
public enum TerminalCommandBuilder {
    public static func ipQoSArguments(for mode: SSHTransportMode) -> [String] {
        mode == .ipQoSDisabled ? ["-o", "IPQoS=none"] : []
    }

    public static func jumpArguments(
        for jumpSpecs: [String],
        knownHostsPath: String? = nil
    ) -> [String] {
        guard !jumpSpecs.isEmpty else { return [] }
        guard let kh = knownHostsPath, !kh.isEmpty else {
            return ["-J", jumpSpecs.joined(separator: ",")]
        }
        // Budujemy łańcuch ProxyCommand z odizolowanym UserKnownHostsFile oraz algorytmami legacy,
        // aby bastiony nie korzystały z systemowego ~/.ssh/known_hosts.
        let quotedKH = MacroExpander.shellQuoted(kh)
        var proxyCmd = ""
        for (idx, rawSpec) in jumpSpecs.enumerated() {
            let (target, port) = splitJumpSpec(rawSpec)
            let quotedTarget = MacroExpander.shellQuoted(target)
            let portFlag = port != nil ? " -p \(port!)" : ""
            let nestedProxy = idx > 0 ? " -o ProxyCommand=\(MacroExpander.shellQuoted(proxyCmd))" : ""
            proxyCmd = "ssh\(portFlag)\(nestedProxy) -o UserKnownHostsFile=\(quotedKH) -o StrictHostKeyChecking=accept-new -o KexAlgorithms=+diffie-hellman-group14-sha1 -o HostKeyAlgorithms=+ssh-rsa -o PubkeyAcceptedAlgorithms=+ssh-rsa -W %h:%p -- \(quotedTarget)"
        }
        return ["-o", "ProxyCommand=\(proxyCmd)"]
    }

    private static func splitJumpSpec(_ spec: String) -> (target: String, port: Int?) {
        // Format: [user@]host[:port] lub [user@][ipv6]:port
        if let bracketEnd = spec.lastIndex(of: "]") {
            let afterBracket = spec.index(after: bracketEnd)
            if afterBracket < spec.endIndex, spec[afterBracket] == ":" {
                let portStr = String(spec[spec.index(after: afterBracket)...])
                if let port = Int(portStr) {
                    return (String(spec[...bracketEnd]), port)
                }
            }
            return (spec, nil)
        }
        if let colon = spec.lastIndex(of: ":"),
           !spec[..<colon].contains(":"),
           let port = Int(String(spec[spec.index(after: colon)...])) {
            return (String(spec[..<colon]), port)
        }
        return (spec, nil)
    }

    public static func transportCacheKey(
        protocolLabel: String,
        hostname: String,
        port: Int,
        username: String,
        jumpSpecs: [String]
    ) -> String {
        let userHost = username.isEmpty ? hostname : "\(username)@\(hostname)"
        let hops = jumpSpecs.joined(separator: ",")
        return "\(protocolLabel)|\(userHost):\(port)|\(hops)"
    }

    public static func identityArguments(for identityFile: String?) -> [String] {
        guard let raw = identityFile?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        return ["-i", raw]
    }

    public static func sshCommand(
        hostname: String,
        port: Int,
        username: String,
        hasPassword: Bool,
        identityFile: String? = nil,
        jumpSpecs: [String],
        knownHostsPath: String,
        transportMode: SSHTransportMode = .system
    ) -> TerminalCommandSpec {
        let target = username.isEmpty ? hostname : "\(username)@\(hostname)"
        let hasIdentity = !(identityFile?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let pubkeyAuth = (hasIdentity || !hasPassword) ? "yes" : "no"
        let args =
            ["-p", "\(port)"]
            + ipQoSArguments(for: transportMode)
            + jumpArguments(for: jumpSpecs, knownHostsPath: knownHostsPath)
            + identityArguments(for: identityFile)
            + [
                "-o", "IdentitiesOnly=yes",
                "-o", "PubkeyAuthentication=\(pubkeyAuth)",
                "-o", "UserKnownHostsFile=\(knownHostsPath)",
                "-o", "StrictHostKeyChecking=accept-new",
                "-o", "KexAlgorithms=+diffie-hellman-group14-sha1",
                "-o", "HostKeyAlgorithms=+ssh-rsa",
                "-o", "PubkeyAcceptedAlgorithms=+ssh-rsa",
                "--",
                target
            ]
        return TerminalCommandSpec(executableName: "ssh", arguments: args)
    }

    public static func sftpCommand(
        hostname: String,
        port: Int,
        username: String,
        identityFile: String? = nil,
        jumpSpecs: [String],
        knownHostsPath: String,
        transportMode: SSHTransportMode = .system
    ) -> TerminalCommandSpec {
        let target = username.isEmpty ? hostname : "\(username)@\(hostname)"
        let args =
            ["-P", "\(port)"]
            + ipQoSArguments(for: transportMode)
            + jumpArguments(for: jumpSpecs, knownHostsPath: knownHostsPath)
            + identityArguments(for: identityFile)
            + [
                "-o", "UserKnownHostsFile=\(knownHostsPath)",
                "-o", "StrictHostKeyChecking=accept-new",
                "-o", "KexAlgorithms=+diffie-hellman-group14-sha1",
                "-o", "HostKeyAlgorithms=+ssh-rsa",
                "-o", "PubkeyAcceptedAlgorithms=+ssh-rsa",
                "--",
                target
            ]
        return TerminalCommandSpec(executableName: "sftp", arguments: args)
    }

    public static func telnetCommand(hostname: String, port: Int) -> TerminalCommandSpec {
        TerminalCommandSpec(executableName: "telnet", arguments: [hostname, "\(port)"])
    }

    /// Arguments for a credential-free transport probe. The probe deliberately reaches
    /// authentication and stops there; it never receives a password or private key.
    public static func probeArguments(
        hostname: String,
        port: Int,
        username: String,
        jumpSpecs: [String],
        knownHostsPath: String,
        transportMode: SSHTransportMode
    ) -> [String] {
        let target = username.isEmpty ? hostname : "\(username)@\(hostname)"
        return [
            "-vv",
            "-o", "BatchMode=yes",
            "-o", "NumberOfPasswordPrompts=0",
            "-o", "PreferredAuthentications=none",
            "-o", "PubkeyAuthentication=no",
            "-o", "ConnectionAttempts=1",
            "-p", "\(port)"
        ]
        + ipQoSArguments(for: transportMode)
        + jumpArguments(for: jumpSpecs, knownHostsPath: knownHostsPath)
        + [
            "-o", "UserKnownHostsFile=\(knownHostsPath)",
            "-o", "StrictHostKeyChecking=accept-new",
            "-o", "KexAlgorithms=+diffie-hellman-group14-sha1",
            "-o", "HostKeyAlgorithms=+ssh-rsa",
            "-o", "PubkeyAcceptedAlgorithms=+ssh-rsa",
            "--",
            target
        ]
    }
}
