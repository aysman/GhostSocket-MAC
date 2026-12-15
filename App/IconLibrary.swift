// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit

/// Curated network vendor, infrastructure device, and core protocol icons,
/// with backward compatibility for legacy mRemoteNG PNG icon names in confCons.xml.
enum IconLibrary {
    struct Entry: Identifiable, Hashable {
        let name: String
        let category: Category
        var id: String { name }
    }

    enum Category: String, CaseIterable {
        case vendors = "Vendors & Devices"
        case infrastructure = "Infrastructure & OS"
        case protocols = "Protocols"
    }

    static let entries: [Entry] = [
        // Vendors & Devices
        Entry(name: "Cisco", category: .vendors),
        Entry(name: "Cisco Switch", category: .vendors),
        Entry(name: "Cisco Router", category: .vendors),
        Entry(name: "Cisco ASA", category: .vendors),
        Entry(name: "Cisco Firepower", category: .vendors),
        Entry(name: "Cisco ISE", category: .vendors),
        Entry(name: "Cisco Meraki", category: .vendors),
        Entry(name: "Fortinet", category: .vendors),
        Entry(name: "FortiGate FW", category: .vendors),
        Entry(name: "FortiSwitch", category: .vendors),
        Entry(name: "Juniper", category: .vendors),
        Entry(name: "Juniper Switch", category: .vendors),
        Entry(name: "Juniper FW", category: .vendors),
        Entry(name: "Palo Alto FW", category: .vendors),
        Entry(name: "Check Point FW", category: .vendors),
        Entry(name: "Aruba", category: .vendors),
        Entry(name: "F5 Load Balancer", category: .vendors),
        Entry(name: "MikroTik", category: .vendors),
        Entry(name: "Ubiquiti", category: .vendors),

        // Infrastructure & OS
        Entry(name: "Switch", category: .infrastructure),
        Entry(name: "Router", category: .infrastructure),
        Entry(name: "Firewall", category: .infrastructure),
        Entry(name: "WiFi", category: .infrastructure),
        Entry(name: "Linux", category: .infrastructure),
        Entry(name: "Windows", category: .infrastructure),
        Entry(name: "ESX", category: .infrastructure),
        Entry(name: "Proxmox", category: .infrastructure),
        Entry(name: "Virtual Machine", category: .infrastructure),
        Entry(name: "Domain Controller", category: .infrastructure),
        Entry(name: "DNS", category: .infrastructure),
        Entry(name: "DHCP", category: .infrastructure),
        Entry(name: "Database", category: .infrastructure),
        Entry(name: "Web Server", category: .infrastructure),
        Entry(name: "Zabbix", category: .infrastructure),
        Entry(name: "OOB", category: .infrastructure),
        Entry(name: "Workstation", category: .infrastructure),

        // Core Protocols
        Entry(name: "SSH", category: .protocols),
        Entry(name: "HTTPS", category: .protocols),
        Entry(name: "HTTP", category: .protocols),
        Entry(name: "RDP", category: .protocols),
        Entry(name: "SFTP", category: .protocols),
        Entry(name: "FTP", category: .protocols),
        Entry(name: "Telnet", category: .protocols),
        Entry(name: "VNC", category: .protocols),
    ]

    static let names: [String] = entries.map(\.name)

    private static var cache: [String: NSImage] = [:]

    static func image(_ name: String) -> NSImage? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return nil }
        if let cached = cache[trimmed] { return cached }

        if let badge = renderBadgeIcon(for: trimmed) {
            cache[trimmed] = badge
            return badge
        }

        // Backward compatibility with legacy mRemoteNG PNG resources (e.g. "mRemoteNG", "PuTTY", "Backup")
        if let url = Bundle.main.url(forResource: trimmed, withExtension: "png"),
           let img = NSImage(contentsOf: url) {
            cache[trimmed] = img
            return img
        }
        return nil
    }

    private struct BadgeSpec {
        let code: String
        let sub: String?
        let fill: NSColor
        let accent: NSColor
        let symbol: String?
    }

    private static func spec(for name: String) -> BadgeSpec? {
        switch name {
        // Cisco family
        case "Cisco":
            return BadgeSpec(code: "CISCO", sub: nil, fill: NSColor(calibratedRed: 0.04, green: 0.45, blue: 0.76, alpha: 1), accent: .white, symbol: nil)
        case "Cisco Switch":
            return BadgeSpec(code: "CISCO", sub: "SW", fill: NSColor(calibratedRed: 0.04, green: 0.45, blue: 0.76, alpha: 1), accent: NSColor(calibratedRed: 0.65, green: 0.90, blue: 1.0, alpha: 1), symbol: "arrow.left.arrow.right")
        case "Cisco Router":
            return BadgeSpec(code: "CISCO", sub: "RTR", fill: NSColor(calibratedRed: 0.03, green: 0.38, blue: 0.66, alpha: 1), accent: NSColor(calibratedRed: 0.65, green: 0.90, blue: 1.0, alpha: 1), symbol: "arrow.triangle.branch")
        case "Cisco ASA":
            return BadgeSpec(code: "ASA", sub: "FW", fill: NSColor(calibratedRed: 0.72, green: 0.16, blue: 0.18, alpha: 1), accent: .white, symbol: "flame.fill")
        case "Cisco Firepower":
            return BadgeSpec(code: "FTD", sub: "NGFW", fill: NSColor(calibratedRed: 0.78, green: 0.20, blue: 0.14, alpha: 1), accent: .white, symbol: "flame.fill")
        case "Cisco ISE":
            return BadgeSpec(code: "ISE", sub: "NAC", fill: NSColor(calibratedRed: 0.12, green: 0.52, blue: 0.42, alpha: 1), accent: .white, symbol: "checkmark.shield.fill")
        case "Cisco Meraki":
            return BadgeSpec(code: "MERAKI", sub: nil, fill: NSColor(calibratedRed: 0.36, green: 0.67, blue: 0.18, alpha: 1), accent: .white, symbol: "cloud.fill")

        // Fortinet family
        case "Fortinet":
            return BadgeSpec(code: "FORTI", sub: nil, fill: NSColor(calibratedRed: 0.82, green: 0.14, blue: 0.16, alpha: 1), accent: .white, symbol: nil)
        case "FortiGate FW":
            return BadgeSpec(code: "FGT", sub: "FW", fill: NSColor(calibratedRed: 0.82, green: 0.14, blue: 0.16, alpha: 1), accent: .white, symbol: "flame.fill")
        case "FortiSwitch":
            return BadgeSpec(code: "FSW", sub: "SW", fill: NSColor(calibratedRed: 0.68, green: 0.14, blue: 0.20, alpha: 1), accent: .white, symbol: "arrow.left.arrow.right")

        // Other Network & Security Vendors
        case "Juniper":
            return BadgeSpec(code: "JUNOS", sub: nil, fill: NSColor(calibratedRed: 0.16, green: 0.44, blue: 0.62, alpha: 1), accent: .white, symbol: nil)
        case "Juniper Switch":
            return BadgeSpec(code: "EX/QFX", sub: "SW", fill: NSColor(calibratedRed: 0.16, green: 0.44, blue: 0.62, alpha: 1), accent: .white, symbol: "arrow.left.arrow.right")
        case "Juniper FW":
            return BadgeSpec(code: "SRX", sub: "FW", fill: NSColor(calibratedRed: 0.70, green: 0.22, blue: 0.18, alpha: 1), accent: .white, symbol: "flame.fill")
        case "Palo Alto FW":
            return BadgeSpec(code: "PAN", sub: "FW", fill: NSColor(calibratedRed: 0.86, green: 0.34, blue: 0.10, alpha: 1), accent: .white, symbol: "flame.fill")
        case "Check Point FW":
            return BadgeSpec(code: "CHKP", sub: "FW", fill: NSColor(calibratedRed: 0.80, green: 0.16, blue: 0.42, alpha: 1), accent: .white, symbol: "shield.lefthalf.filled")
        case "Aruba":
            return BadgeSpec(code: "ARUBA", sub: nil, fill: NSColor(calibratedRed: 0.88, green: 0.42, blue: 0.08, alpha: 1), accent: .white, symbol: "wifi")
        case "F5 Load Balancer":
            return BadgeSpec(code: "F5", sub: "BIG-IP", fill: NSColor(calibratedRed: 0.76, green: 0.12, blue: 0.22, alpha: 1), accent: .white, symbol: "arrow.triangle.swap")
        case "MikroTik":
            return BadgeSpec(code: "MTIK", sub: "RTR", fill: NSColor(calibratedRed: 0.26, green: 0.30, blue: 0.36, alpha: 1), accent: .white, symbol: "arrow.triangle.branch")
        case "Ubiquiti":
            return BadgeSpec(code: "UNIFI", sub: nil, fill: NSColor(calibratedRed: 0.05, green: 0.46, blue: 0.84, alpha: 1), accent: .white, symbol: "wifi")

        // Generic Infrastructure & OS
        case "Switch":
            return BadgeSpec(code: "SW", sub: nil, fill: NSColor(calibratedRed: 0.25, green: 0.36, blue: 0.72, alpha: 1), accent: .white, symbol: "arrow.left.arrow.right")
        case "Router":
            return BadgeSpec(code: "RTR", sub: nil, fill: NSColor(calibratedRed: 0.14, green: 0.52, blue: 0.34, alpha: 1), accent: .white, symbol: "arrow.triangle.branch")
        case "Firewall":
            return BadgeSpec(code: "FW", sub: nil, fill: NSColor(calibratedRed: 0.78, green: 0.20, blue: 0.16, alpha: 1), accent: .white, symbol: "flame.fill")
        case "WiFi":
            return BadgeSpec(code: "WIFI", sub: nil, fill: NSColor(calibratedRed: 0.12, green: 0.50, blue: 0.82, alpha: 1), accent: .white, symbol: "wifi")
        case "Linux":
            return BadgeSpec(code: "LINUX", sub: nil, fill: NSColor(calibratedRed: 0.18, green: 0.22, blue: 0.26, alpha: 1), accent: NSColor(calibratedRed: 0.96, green: 0.76, blue: 0.20, alpha: 1), symbol: "terminal.fill")
        case "Windows":
            return BadgeSpec(code: "WIN", sub: nil, fill: NSColor(calibratedRed: 0.06, green: 0.44, blue: 0.82, alpha: 1), accent: .white, symbol: "pc")
        case "ESX":
            return BadgeSpec(code: "ESXi", sub: nil, fill: NSColor(calibratedRed: 0.34, green: 0.32, blue: 0.68, alpha: 1), accent: .white, symbol: "square.stack.3d.up.fill")
        case "Proxmox":
            return BadgeSpec(code: "PVE", sub: nil, fill: NSColor(calibratedRed: 0.85, green: 0.42, blue: 0.12, alpha: 1), accent: .white, symbol: "square.stack.3d.up.fill")
        case "Virtual Machine":
            return BadgeSpec(code: "VM", sub: nil, fill: NSColor(calibratedRed: 0.46, green: 0.28, blue: 0.72, alpha: 1), accent: .white, symbol: "macwindow")
        case "Domain Controller":
            return BadgeSpec(code: "AD DC", sub: nil, fill: NSColor(calibratedRed: 0.14, green: 0.42, blue: 0.68, alpha: 1), accent: .white, symbol: "person.2.badge.key.fill")
        case "DNS":
            return BadgeSpec(code: "DNS", sub: nil, fill: NSColor(calibratedRed: 0.16, green: 0.48, blue: 0.72, alpha: 1), accent: .white, symbol: "globe")
        case "DHCP":
            return BadgeSpec(code: "DHCP", sub: nil, fill: NSColor(calibratedRed: 0.20, green: 0.54, blue: 0.58, alpha: 1), accent: .white, symbol: "network")
        case "Database":
            return BadgeSpec(code: "DB", sub: nil, fill: NSColor(calibratedRed: 0.62, green: 0.42, blue: 0.14, alpha: 1), accent: .white, symbol: "cylinder.split.1x2.fill")
        case "Web Server":
            return BadgeSpec(code: "WEB", sub: nil, fill: NSColor(calibratedRed: 0.12, green: 0.52, blue: 0.64, alpha: 1), accent: .white, symbol: "globe")
        case "Zabbix":
            return BadgeSpec(code: "ZBX", sub: nil, fill: NSColor(calibratedRed: 0.80, green: 0.14, blue: 0.16, alpha: 1), accent: .white, symbol: "waveform.path.ecg")
        case "OOB":
            return BadgeSpec(code: "OOB", sub: "MGMT", fill: NSColor(calibratedRed: 0.28, green: 0.34, blue: 0.42, alpha: 1), accent: NSColor(calibratedRed: 0.98, green: 0.78, blue: 0.24, alpha: 1), symbol: "cpu")
        case "Workstation":
            return BadgeSpec(code: "WKS", sub: nil, fill: NSColor(calibratedRed: 0.34, green: 0.38, blue: 0.44, alpha: 1), accent: .white, symbol: "desktopcomputer")

        // Core Protocols
        case "SSH":
            return BadgeSpec(code: "SSH", sub: nil, fill: NSColor(calibratedRed: 0.14, green: 0.56, blue: 0.30, alpha: 1), accent: .white, symbol: "terminal.fill")
        case "HTTPS":
            return BadgeSpec(code: "HTTPS", sub: nil, fill: NSColor(calibratedRed: 0.10, green: 0.48, blue: 0.74, alpha: 1), accent: .white, symbol: "lock.fill")
        case "HTTP":
            return BadgeSpec(code: "HTTP", sub: nil, fill: NSColor(calibratedRed: 0.24, green: 0.54, blue: 0.78, alpha: 1), accent: .white, symbol: "globe")
        case "RDP", "Remote Desktop":
            return BadgeSpec(code: "RDP", sub: nil, fill: NSColor(calibratedRed: 0.28, green: 0.32, blue: 0.74, alpha: 1), accent: .white, symbol: "display")
        case "SFTP":
            return BadgeSpec(code: "SFTP", sub: nil, fill: NSColor(calibratedRed: 0.12, green: 0.52, blue: 0.50, alpha: 1), accent: .white, symbol: "arrow.up.arrow.down")
        case "FTP":
            return BadgeSpec(code: "FTP", sub: nil, fill: NSColor(calibratedRed: 0.30, green: 0.50, blue: 0.62, alpha: 1), accent: .white, symbol: "folder.fill")
        case "Telnet":
            return BadgeSpec(code: "TNET", sub: nil, fill: NSColor(calibratedRed: 0.72, green: 0.42, blue: 0.12, alpha: 1), accent: .white, symbol: "terminal")
        case "VNC":
            return BadgeSpec(code: "VNC", sub: nil, fill: NSColor(calibratedRed: 0.48, green: 0.28, blue: 0.66, alpha: 1), accent: .white, symbol: "rectangle.on.rectangle")

        default:
            return nil
        }
    }

    private static func renderBadgeIcon(for name: String) -> NSImage? {
        guard let spec = spec(for: name) else { return nil }
        let size = NSSize(width: 32, height: 32)
        let image = NSImage(size: size, flipped: false) { rect in
            let bounds = rect.insetBy(dx: 1.5, dy: 1.5)
            let path = NSBezierPath(roundedRect: bounds, xRadius: 6.5, yRadius: 6.5)
            spec.fill.setFill()
            path.fill()

            NSColor.white.withAlphaComponent(0.22).setStroke()
            path.lineWidth = 1.0
            path.stroke()

            let paragraph = NSMutableParagraphStyle()
            paragraph.alignment = .center

            if let symName = spec.symbol,
               let sym = NSImage(systemSymbolName: symName, accessibilityDescription: nil) {
                let cfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .semibold)
                let configured = sym.withSymbolConfiguration(cfg) ?? sym
                let tinted = NSImage(size: configured.size, flipped: false) { sRect in
                    configured.draw(in: sRect)
                    spec.accent.set()
                    sRect.fill(using: .sourceAtop)
                    return true
                }
                let symSize = NSSize(width: 14, height: 14)
                let symOrigin = NSPoint(x: (rect.width - symSize.width) / 2.0,
                                        y: rect.height - symSize.height - 3.5)
                tinted.draw(in: NSRect(origin: symOrigin, size: symSize))

                let labelText = spec.sub ?? spec.code
                let fontSize: CGFloat = labelText.count >= 5 ? 7.2 : 8.2
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: fontSize, weight: .bold),
                    .foregroundColor: spec.accent,
                    .paragraphStyle: paragraph
                ]
                let str = NSAttributedString(string: labelText, attributes: attrs)
                str.draw(in: NSRect(x: 1.5, y: 2.5, width: rect.width - 3.0, height: 11.0))
            } else {
                let fontSize: CGFloat = spec.code.count >= 6 ? 7.5 : (spec.code.count == 5 ? 8.5 : 10.0)
                let attrs: [NSAttributedString.Key: Any] = [
                    .font: NSFont.systemFont(ofSize: fontSize, weight: .heavy),
                    .foregroundColor: spec.accent,
                    .paragraphStyle: paragraph
                ]
                let str = NSAttributedString(string: spec.code, attributes: attrs)
                let textHeight: CGFloat = 13.0
                str.draw(in: NSRect(x: 1.5, y: (rect.height - textHeight) / 2.0 - 0.5,
                                    width: rect.width - 3.0, height: textHeight))
            }
            return true
        }
        image.isTemplate = false
        return image
    }
}
