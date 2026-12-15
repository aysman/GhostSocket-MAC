// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Cross-platform timestamped backup and retention manager for connection XML files.
public enum BackupManager {
    /// Creates a timestamped backup copy of `url` inside `<parent>/backups/` and prunes
    /// older copies exceeding `keepCount`. A `keepCount` of 0 disables new backups without
    /// deleting existing ones.
    public static func backUp(_ url: URL, keepCount: Int) {
        guard keepCount > 0, FileManager.default.fileExists(atPath: url.path) else { return }
        let backups = url.deletingLastPathComponent()
            .appendingPathComponent("backups", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: backups,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: backups.path)

        let base = url.deletingPathExtension().lastPathComponent
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyy-MM-dd_HHmmss"
        fmt.locale = Locale(identifier: "en_US_POSIX")
        let stamp = fmt.string(from: Date())
        let dest = backups.appendingPathComponent("\(base)-\(stamp).xml")
        if (try? FileManager.default.copyItem(at: url, to: dest)) != nil {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: dest.path)
        }

        prune(backups, base: base, keep: keepCount)
    }

    public static func prune(_ dir: URL, base: String, keep: Int) {
        guard let all = try? FileManager.default.contentsOfDirectory(
            at: dir, includingPropertiesForKeys: nil
        ) else { return }
        let prefix = base + "-"
        let suffix = ".xml"
        let mine = all.map(\.lastPathComponent).filter { name in
            guard name.hasPrefix(prefix), name.hasSuffix(suffix) else { return false }
            let stampStart = name.index(name.startIndex, offsetBy: prefix.count)
            let stampEnd = name.index(name.endIndex, offsetBy: -suffix.count)
            guard stampStart < stampEnd else { return false }
            let stamp = name[stampStart..<stampEnd]
            // Expected timestamp format: yyyy-MM-dd_HHmmss (17 characters)
            guard stamp.count == 17 else { return false }
            for (offset, ch) in stamp.enumerated() {
                switch offset {
                case 4, 7:
                    if ch != "-" { return false }
                case 10:
                    if ch != "_" { return false }
                default:
                    if !ch.isNumber { return false }
                }
            }
            return true
        }
        for name in mine.sorted(by: >).dropFirst(keep) {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(name))
        }
    }
}
