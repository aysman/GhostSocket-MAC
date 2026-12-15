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

    /// Single-pass scanner for External Tool macros: prevents recursive macro expansion
    /// (e.g. %Name% containing "%Port%") and handles surrounding single/double quotes safely.
    public static func substituteMacros(_ template: String, node: MRNGNode) -> String {
        let map: [String: String] = [
            "%Host%": node.hostname,
            "%Hostname%": node.hostname,
            "%Username%": node.username,
            "%User%": node.username,
            "%Port%": "\(node.port)",
            "%Domain%": node.domain,
            "%Name%": node.name,
            "%Description%": node.descr,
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
                var matchedKey: String?
                var matchedVal: String?
                for (k, v) in map where template[idx...].hasPrefix(k) {
                    matchedKey = k
                    matchedVal = v
                    break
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
