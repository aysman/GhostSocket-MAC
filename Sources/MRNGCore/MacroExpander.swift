// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Single-pass macro expander for External Tools with shell-safe quoting.
public enum MacroExpander {
    public static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    public static func escapeForDoubleQuotes(_ value: String) -> String {
        var out = ""
        for ch in value {
            switch ch {
            case "\\", "\"", "$", "`":
                out.append("\\")
                out.append(ch)
            default:
                out.append(ch)
            }
        }
        return out
    }

    public static func escapeInsideSingleQuotes(_ value: String) -> String {
        value.replacingOccurrences(of: "'", with: "'\\''")
    }

    /// Detects %Password% regardless of letter casing (%password%, %PASSWORD%, etc.).
    public static func containsPasswordMacro(_ template: String) -> Bool {
        template.range(of: "%password%", options: [.caseInsensitive]) != nil
    }

    /// Returns a minimal, scrubbed environment dictionary for external tool subprocesses,
    /// stripping secret-bearing variables (tokens, API keys, credentials) while preserving
    /// standard terminal/locale variables and SSH_AUTH_SOCK.
    public static func sanitizedEnvironment(
        from env: [String: String] = ProcessInfo.processInfo.environment
    ) -> [String: String] {
        let allowedExact: Set<String> = [
            "PATH", "HOME", "USER", "LOGNAME", "SHELL",
            "TERM", "COLORTERM", "TMPDIR", "LANG", "SSH_AUTH_SOCK"
        ]
        let secretFragments = [
            "TOKEN", "SECRET", "PASSWORD", "PASSWD",
            "CREDENTIAL", "API_KEY", "APIKEY", "PRIVATE_KEY",
            "AWS_", "GITHUB_", "OPENAI_", "ANTHROPIC_", "GEMINI_"
        ]

        var clean: [String: String] = [:]
        for (key, value) in env {
            let upper = key.uppercased()
            if secretFragments.contains(where: { upper.contains($0) }) {
                continue
            }
            if allowedExact.contains(upper) || upper.hasPrefix("LC_") {
                clean[key] = value
            }
        }
        if clean["TERM"] == nil {
            clean["TERM"] = "xterm-256color"
        }
        return clean
    }

    /// Single-pass scanner for External Tool macros: prevents recursive macro expansion
    /// (e.g. %Name% containing "%Port%") and handles surrounding single/double quotes safely.
    public static func substituteMacros(_ template: String, node: MRNGNode) -> String {
        let uriScheme = node.protocolType.lowercased()
        let uri = node.hostname.isEmpty ? "" : "\(uriScheme)://\(node.hostname):\(node.port)"
        let entries: [(key: String, value: String)] = [
            ("%hostname%", node.hostname),
            ("%host%", node.hostname),
            ("%username%", node.username),
            ("%user%", node.username),
            ("%port%", "\(node.port)"),
            ("%domain%", node.domain),
            ("%name%", node.name),
            ("%description%", node.descr),
            ("%uri%", uri),
            ("%macaddress%", node.attributes["MacAddress"] ?? ""),
            ("%userfield%", node.attributes["UserField"] ?? ""),
        ]

        var result = ""
        var idx = template.startIndex
        var quoteState: Character? = nil

        while idx < template.endIndex {
            let ch = template[idx]

            if ch == "\\" && quoteState != "'" {
                let next = template.index(after: idx)
                result.append(ch)
                if next < template.endIndex {
                    result.append(template[next])
                    idx = template.index(after: next)
                } else {
                    idx = next
                }
                continue
            }

            if ch == "'" || ch == "\"" {
                if quoteState == nil {
                    quoteState = ch
                } else if quoteState == ch {
                    quoteState = nil
                }
                result.append(ch)
                idx = template.index(after: idx)
                continue
            }

            if ch == "%" {
                let remaining = template[idx...]
                var matchedKey: String?
                var matchedVal: String?
                for entry in entries {
                    if remaining.count >= entry.key.count {
                        let candidate = remaining.prefix(entry.key.count)
                        if candidate.caseInsensitiveCompare(entry.key) == .orderedSame {
                            matchedKey = entry.key
                            matchedVal = entry.value
                            break
                        }
                    }
                }
                if let k = matchedKey, let v = matchedVal {
                    switch quoteState {
                    case "'":
                        result.append(escapeInsideSingleQuotes(v))
                    case "\"":
                        result.append(escapeForDoubleQuotes(v))
                    default:
                        result.append(shellQuoted(v))
                    }
                    idx = template.index(idx, offsetBy: k.count)
                    continue
                }
            }

            result.append(ch)
            idx = template.index(after: idx)
        }

        return result
    }
}
