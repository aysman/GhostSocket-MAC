// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Network CLI Syntax Highlighter (Buffer Attribute Theme-Aware)

import Foundation
import SwiftTerm

/// Theme-aware buffer cell colorizer for network equipment CLI output
/// (Cisco, Fortinet, Check Point, Palo Alto, Juniper, Linux).
///
/// Maps matched tokens to standard ANSI palette indices (3...6, 9...14) so colors
/// automatically adapt to whichever `TerminalTheme` is active, without
/// altering incoming byte streams or overriding device-supplied colors.
final class NetworkSyntaxHighlighter {
    private struct Rule {
        let regex: NSRegularExpression
        let groupColors: [(group: Int, ansiIndex: UInt8)]
    }

    // ANSI palette indices (0-15) resolved dynamically from active TerminalTheme:
    // 3  = Amber / Yellow (Layer 2 switching, VLAN lists, EtherChannel, FHRP/HA)
    // 4  = Blue           (transport protocols & network services)
    // 5  = Purple/Magenta (routing peers, route-map/prefix-list/ACL/QoS, 6-byte MAC)
    // 6  = Teal / Cyan    (structural declarations: description, name, match-any, interface, ip)
    // 9  = Bright Red     (critical / negative states)
    // 10 = Bright Green   (healthy / positive states)
    // 11 = Bright Yellow  (interfaces + destination 'any' in 'any any')
    // 12 = Bright Blue    (AAA, security, cryptography, VPN, NAT, key fingerprints)
    // 13 = Bright Magenta (routing engines, address-family, VRF, network/route)
    // 14 = Bright Cyan    (IPv4/CIDR, IPv6, timestamps, uptimes, dates, source/single 'any')
    private static let rules: [Rule] = {
        let L = "(?<![A-Za-z0-9_-])"
        let R = "(?![A-Za-z0-9_-])"

        func make(
            _ pattern: String,
            _ index: UInt8,
            options: NSRegularExpression.Options = []
        ) -> Rule {
            let rx = try! NSRegularExpression(pattern: pattern, options: options)
            return Rule(regex: rx, groupColors: [(0, index)])
        }

        func makeGroups(
            _ pattern: String,
            _ groups: [(Int, UInt8)],
            options: NSRegularExpression.Options = []
        ) -> Rule {
            let rx = try! NSRegularExpression(pattern: pattern, options: options)
            return Rule(regex: rx, groupColors: groups)
        }

        return [
            // 1. Critical / negative states -> Bright Red (9)
            make(
                "\(L)(?:administratively\\s+down|err-disabled|down/down|down/init|down|deny|drop|discard|block|reject|reset-both|reset-client|reset-server|quarantine|expired|failed|failure|error|shutdown|disconnected|unreachable|inactive)\(R)",
                9,
                options: [.caseInsensitive]
            ),
            // 2. Healthy / positive states -> Bright Green (10)
            make(
                "\(L)(?:standby\\s+ready|up/up|connected|established|synchronized|synced|online|ready|active|allow|accept|permit|enabled|reachable|forwarding|master|primary|pass|up)\(R)",
                10,
                options: [.caseInsensitive]
            ),
            // 3. 'any any' pair: first 'any' -> Bright Cyan (14), second 'any' -> Bright Yellow (11)
            makeGroups(
                "\(L)(any)\\s+(any)\(R)",
                [(1, 14), (2, 11)],
                options: [.caseInsensitive]
            ),
            // 4. Timestamps, dates & compact network uptimes (19:19:50, 2y11w, 4w3d, Nov 10 2026) -> Bright Cyan (14)
            make(
                "\\b(?:[01]?\\d|2[0-3]):[0-5]\\d:[0-5]\\d(?:\\.\\d{1,6})?\\b|\\b(?:\\d+[ywdhms]){2,6}\\b|\\b\\d{4}[-/]\\d{2}[-/]\\d{2}\\b|\\b(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\\s+\\d{1,2}(?:,)?\\s+\\d{4}\\b|\\b\\d{1,2}\\s+(?:Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec)\\s+\\d{4}\\b",
                14,
                options: [.caseInsensitive]
            ),
            // 5. IPv4 / CIDR, IPv6 and standalone 'any'/'any4'/'any6' -> Bright Cyan (14)
            make(
                "\\b(?:(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)\\.){3}(?:25[0-5]|2[0-4]\\d|1\\d\\d|[1-9]?\\d)(?:/(?:3[0-2]|[12]?\\d))?\\b",
                14
            ),
            make(
                "(?<![0-9A-Fa-f:])(?:[0-9A-Fa-f]{1,4}:){2,7}[0-9A-Fa-f]{0,4}(?:/(?:12[0-8]|1[01]\\d|[1-9]?\\d))?(?![0-9A-Fa-f:])",
                14
            ),
            make(
                "\(L)(?:any4|any6|any)\(R)",
                14,
                options: [.caseInsensitive]
            ),
            // 6. Physical & logical network interfaces -> Bright Yellow (11)
            make(
                "\\b(?:(?:TwentyFiveGigE|HundredGigE|FortyGigabitEthernet|TenGigabitEthernet|GigabitEthernet|FastEthernet|Ethernet|Management|Port-channel|Loopback|Tunnel|Vlan|Serial|BDI|nve|mgmt|Gi|Te|Twe|Hu|Fo|Fa|Po|Lo|Tu)[0-9]+(?:[/.:-][0-9]+)*|(?:ge|xe|et|ae)-[0-9]+/[0-9]+/[0-9]+(?:\\.[0-9]+)?|(?:ethernet|ae|tunnel|loopback|vlan)[0-9]+(?:/[0-9]+)?(?:\\.[0-9]+)?|(?:eth|ens|enp|eno|bond|wan|port|wrp|irb|lo)[0-9]+(?:[._:-][0-9]+)*|ssl\\.root|management|mgmt|outside|inside|untrust|trust|dmz)\\b",
                11,
                options: [.caseInsensitive]
            ),
            // 7. Layer 2 switching, VLANs, EtherChannel & FHRP high-availability -> Amber / Yellow (3)
            make(
                "\\bvlan\\s+[0-9]{1,4}(?:\\s*[-,]\\s*[0-9]{1,4})*\\b",
                3,
                options: [.caseInsensitive]
            ),
            make(
                "\(L)(?:switchport|channel-group|virtual-wire|clusterxl|cluster|failover|standby|vlan|vrrp|hsrp|glbp|lacp|pagp|rstp|mstp|stp|cdp|lldp|ha)\(R)",
                3,
                options: [.caseInsensitive]
            ),
            // 8. Routing engines, address families & VRF context -> Bright Magenta (13)
            make(
                "\(L)(?:routing-instances|routing-options|virtual-router|exit-address-family|address-family|protocols|router|family|inet6|inet|vdom|vsys|vrf|bgp|ospf|eigrp|isis|rip|mpls|ldp|rsvp|bfd|pim|msdp|static|route|network)\(R)",
                13,
                options: [.caseInsensitive]
            ),
            // 9. Routing peers, route filtering, ACLs, QoS & object policies -> Purple / Magenta (5)
            make(
                "\(L)(?:security-zone|from-zone|to-zone|rulebase|policies|policy|zones|zone|neighbor|route-map|prefix-list|access-list|policy-map|class-map|network-object|service-object|port-object|icmp-object|protocol-object|object-group|object|address-book|address-set|address-group|service-group|network-group|service-tcp|service-udp|service-icmp|ip-netmask|ip-range|addrgrp6|addrgrp|address6|address|extended|standard|advanced|srcintf|dstintf|srcaddr|dstaddr|application|ippool|fqdn|host|group|vip|term|filter|orf)\(R)",
                5,
                options: [.caseInsensitive]
            ),
            // 10. Security, AAA, cryptography, VPN & NAT -> Bright Blue (12)
            make(
                "\(L)(?:threat-prevention|https-inspection|ssl-ssh-profile|global-protect|anti-virus|anti-bot|ips-sensor|av-profile|firewall|security|aaa|username|enable|crypto|cipher|authentication|authorization|accounting|radius|tacacs\\+|tacacs|ldaps|ldap|kerberos|ipsec|ikev2|ikev1|isakmp|tunnel-group|group-policy|ips|sic|vpn|nat|pptp|l2tp)\(R)",
                12,
                options: [.caseInsensitive]
            ),
            // 10b. Cipher suites, encryption algorithms, KEX & MACs -> Bright Blue (12)
            make(
                "(?i)\\b(?:aes(?:128|192|256)(?:-(?:ctr|cbc|gcm(?:@openssh\\.com)?|ccm))?|chacha20-poly1305(?:@openssh\\.com)?|3des-cbc|des-cbc|blowfish-cbc|cast128-cbc|arcfour(?:128|256)?|camellia(?:128|192|256)-(?:cbc|gcm)|salsa20|twofish|TLS_(?:AES_(?:128|256)_GCM_SHA(?:256|384)|CHACHA20_POLY1305_SHA256|ECDHE_(?:ECDSA|RSA)_WITH_[A-Z0-9_]+|DHE_RSA_WITH_[A-Z0-9_]+|RSA_WITH_[A-Z0-9_]+)|ECDHE-(?:RSA|ECDSA)-[A-Z0-9\\-]+|DHE-(?:RSA|DSS)-[A-Z0-9\\-]+|curve25519-sha256(?:@libssh\\.org)?|ecdh-sha2-nistp(?:256|384|521)|diffie-hellman-group(?:\\d+-sha\\d+|14-sha256|16-sha512|18-sha512|-exchange-sha(?:1|256))|hmac-(?:sha(?:1|2-256|2-512)|md5)(?:-etm@openssh\\.com)?|umac-(?:64|128)(?:-etm@openssh\\.com)?|aes|3des|des|sha512|sha384|sha256|sha1|md5|rsa|ecdsa|ed25519|dsa|dh|ecdh)\\b",
                12
            ),
            // 11. Long colon-separated cryptographic hashes / key fingerprints (8+ bytes) -> Bright Blue (12)
            make(
                "(?<![0-9A-Fa-f:-])(?:[0-9A-Fa-f]{2}:){7,}[0-9A-Fa-f]{2}(?![0-9A-Fa-f:-])",
                12
            ),
            // 12. 6-byte MAC addresses and standalone MAC keyword -> Purple / Magenta (5)
            make(
                "(?<![0-9A-Fa-f:-])(?:[0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}(?![0-9A-Fa-f:-])|\\b(?:[0-9A-Fa-f]{4}\\.){2}[0-9A-Fa-f]{4}\\b|(?i)\\b(?:mac-address|mac)\\b",
                5
            ),
            // 13. Transport protocols & network services -> Blue (4)
            make(
                "\(L)(?:tcp|udp|icmp6|icmp|ipv6|arp|rpc|esp|ah|gre|igmp|ssh|telnet|https|http|dns|dhcp|bootps|bootpc|ntp|snmp-server|snmptrap|snmp|syslog|tftp|sftp|ftp|scp|smtp|pop3|imap|netbios|rdp|smb|cifs|nfs|sip|rtp)\(R)",
                4,
                options: [.caseInsensitive]
            ),
            // 14. Structural declarations, descriptions & names -> Teal / Cyan (6)
            make(
                "\(L)(?:destination|description|remark|version|interface|match-any|action|config|source|match|unset|unit|edit|next|then|name|set|end|ip)\(R)",
                6,
                options: [.caseInsensitive]
            )
        ]
    }()

    /// Per-row content hash cache for currently visible screen rows.
    /// Avoids re-running all regex rules on unchanged lines during typing or scrolling.
    private var lastVisibleRowHashes: [Int] = []
    private var lastGridCols: Int = 0

    func invalidateCache() {
        lastVisibleRowHashes.removeAll(keepingCapacity: true)
        lastGridCols = 0
    }

    /// Scans visible rows in the active terminal buffer and applies ANSI palette
    /// foreground colors to matched network tokens that still have default foreground.
    /// Returns `true` if at least one cell was updated.
    @discardableResult
    func highlightVisibleRows(in terminal: Terminal) -> Bool {
        guard !terminal.isCurrentBufferAlternate else { return false }

        let rowCount = terminal.rows
        let colCount = terminal.cols
        guard rowCount > 0, colCount > 0 else { return false }

        if lastVisibleRowHashes.count != rowCount || lastGridCols != colCount {
            lastVisibleRowHashes = Array(repeating: 0, count: rowCount)
            lastGridCols = colCount
        }

        var changedAny = false
        var utf16ToCol = ContiguousArray<Int>()
        utf16ToCol.reserveCapacity(colCount)

        struct MatchSpan {
            let range: NSRange
            let ansiIndex: UInt8
        }
        var spans: [MatchSpan] = []

        for row in 0..<rowCount {
            guard let line = terminal.getLine(row: row) else {
                lastVisibleRowHashes[row] = 0
                continue
            }

            // Build line string, compute content hash and map UTF-16 offsets to buffer columns
            var lineText = ""
            lineText.reserveCapacity(colCount)
            utf16ToCol.removeAll(keepingCapacity: true)

            var hasher = Hasher()
            var lastNonSpaceUtf16 = 0
            for col in 0..<colCount {
                let cell = line[col]
                let ch = cell.getCharacter()
                hasher.combine(ch)
                let str = String(ch)
                let units = str.utf16.count
                for _ in 0..<units {
                    utf16ToCol.append(col)
                }
                lineText.append(str)
                if ch != " " {
                    lastNonSpaceUtf16 = utf16ToCol.count
                }
            }

            guard lastNonSpaceUtf16 > 0 else {
                lastVisibleRowHashes[row] = 0
                continue
            }

            let rowHash = hasher.finalize()
            if lastVisibleRowHashes[row] == rowHash {
                continue
            }
            lastVisibleRowHashes[row] = rowHash

            let searchRange = NSRange(location: 0, length: lastNonSpaceUtf16)

            spans.removeAll(keepingCapacity: true)
            for rule in Self.rules {
                rule.regex.enumerateMatches(in: lineText, options: [], range: searchRange) { match, _, _ in
                    guard let m = match else { return }
                    for (group, ansiIndex) in rule.groupColors where group < m.numberOfRanges {
                        let targetRange = m.range(at: group)
                        guard targetRange.location != NSNotFound, targetRange.length > 0 else { continue }
                        let overlaps = spans.contains { NSIntersectionRange($0.range, targetRange).length > 0 }
                        if !overlaps {
                            spans.append(MatchSpan(range: targetRange, ansiIndex: ansiIndex))
                        }
                    }
                }
            }

            guard !spans.isEmpty else { continue }

            for span in spans {
                let endUtf16 = min(span.range.location + span.range.length, utf16ToCol.count)
                guard span.range.location < endUtf16 else { continue }
                let startCol = utf16ToCol[span.range.location]
                let endCol = utf16ToCol[endUtf16 - 1]
                guard startCol <= endCol else { continue }

                for col in startCol...endCol {
                    var cell = line[col]
                    // Preserve any explicit color already set by the remote device
                    if cell.attribute.fg == .defaultColor {
                        cell.attribute = Attribute(
                            foreground: .ansi256(code: span.ansiIndex),
                            background: cell.attribute.bg,
                            style: cell.attribute.style,
                            underlineStyle: cell.attribute.underlineStyle,
                            underlineColor: cell.attribute.underlineColor
                        )
                        line[col] = cell
                        changedAny = true
                    }
                }
            }
        }

        return changedAny
    }
}
