// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import AppKit
import MRNGCore

extension AppModel {
    // MARK: - External Tools

    func substituteMacros(_ template: String, node: MRNGNode) -> String {
        MacroExpander.substituteMacros(template, node: node)
    }

    /// The External Tool an IntApp connection names (its ExtApp), as mRemoteNG matches it:
    /// by display name, ignoring case.
    func externalTool(named name: String) -> ExternalTool? {
        let wanted = name.trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return nil }
        return externalTools.first { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
    }

    /// Run an external tool in a terminal tab (via /bin/sh -lc).
    func runTool(_ tool: ExternalTool, on node: MRNGNode, title: String? = nil) {
        guard !MacroExpander.containsPasswordMacro(tool.commandLine) else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "External Tool blocked"
            alert.informativeText = "For security, GhostSocket does not pass passwords to external tools. Remove %Password% from this tool."
            alert.runModal()
            return
        }
        let cmd = substituteMacros(tool.commandLine, node: node)
        let session = Session(
            title: title ?? "\(tool.name): \(node.name)",
            kind: .externalTool,
            node: node,
            password: "",
            panel: node.panel.isEmpty ? "General" : node.panel,
            command: cmd
        )
        let around: Session.NameInTitle? = switch title {
        case nil: Session.NameInTitle(prefix: "\(tool.name): ")
        case node.name: .plain
        default: nil
        }
        open(session, nameInTitle: around)
    }

    /// Open an SFTP tab (a terminal running sftp) for an SSH connection.
    func openSFTP(_ node: MRNGNode) {
        guard !node.isContainer else { return }
        if nodeRequiresUnlockedVault(node) {
            pendingVaultUnlockNode = node
            return
        }
        let session = Session(
            title: node.name + " (SFTP)",
            kind: .sftp,
            node: node,
            password: decryptedPassword(for: node),
            panel: node.panel.isEmpty ? "General" : node.panel,
            hops: hops(for: node)
        )
        open(session, nameInTitle: Session.NameInTitle(suffix: " (SFTP)"))
    }

    func renameSession(_ id: UUID, to title: String) {
        guard let idx = sessions.firstIndex(where: { $0.id == id }), !title.isEmpty else { return }
        sessions[idx].title = title
        sessions[idx].nameInTitle = nil
    }

    /// Called by the terminal coordinator when the remote shell emits an OSC
    /// 0/1/2 title (typical zsh precmd: "user@host:cwd"). Gated by a setting.
    func updateTitleFromTerminal(_ id: UUID, _ title: String) {
        guard updateTabTitleFromTerminal else { return }
        renameSession(id, to: title)
    }

    func copyPassword(_ session: Session) {
        // From the node, not the session's snapshot: after editing the credentials of an
        // open tab, the snapshot still holds what was used at connect time.
        SecurePasteboard.copySecret(decryptedPassword(for: session.node))
    }

    /// Send Ctrl+Alt+Del to the given RDP session.
    func sendCtrlAltDel(_ session: Session) {
        NotificationCenter.default.post(name: .mrngSendCAD, object: session.id)
    }

    func promptAndRename(_ session: Session) {
        let alert = NSAlert()
        alert.messageText = t("Rename.Title")
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = session.title
        alert.accessoryView = field
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: t("Delete.Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            renameSession(session.id, to: field.stringValue)
        }
    }
}
