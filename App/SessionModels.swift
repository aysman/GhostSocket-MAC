// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import AppKit
import MRNGCore

/// Copies a secret to the macOS pasteboard and removes it after 30 seconds,
/// but only if the pasteboard still contains the value written by GhostSocket.
/// Content copied later by the user is never cleared.
@MainActor
enum SecurePasteboard {
    @discardableResult
    static func copySecret(
        _ secret: String,
        clearAfter delay: TimeInterval = 30
    ) -> Bool {
        guard !secret.isEmpty else { return false }

        let coordinator = ClipboardCoordinator.shared
        guard coordinator.copyText(secret) else { return false }
        let expectedChangeCount = coordinator.currentChangeCount

        DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
            guard coordinator.currentChangeCount == expectedChangeCount,
                  coordinator.readText() == secret else { return }
            NSPasteboard.general.clearContents()
        }
        return true
    }
}

/// An open session backed by a tab.
struct Session: Identifiable {
    enum Kind { case ssh, telnet, http, externalApp, rdp, sftp, externalTool, unsupported }
    let id = UUID()
    var title: String
    let kind: Kind
    let node: MRNGNode
    let password: String
    let panel: String
    var command: String? = nil // for .externalTool: the resolved command line
    /// RD Gateway password, decrypted like `password`. Empty when the gateway takes the
    /// connection's own logon, or when there is no gateway.
    var gatewayPassword: String = ""
    /// Opened from an .rdp file or an rdp:// link: the node is not in the configuration,
    /// so the session is never remembered for restore and keeps the password it was given.
    var temporary = false
    /// Jump hosts to reach this one through, outermost first. Empty for a direct
    /// connection and for every protocol that does not go out over ssh.
    var hops: [Hop] = []
    /// Out-of-Band (OOB) console mode: sends Enter after stage-1 authentication and logs into the target device.
    var oobEnabled: Bool = false
    var oobUsername: String = ""
    var oobPassword: String = ""
    /// What stands before and after the connection's name in the title, so the tab follows
    /// when the connection is renamed. nil when the title is not the name's (renamed by
    /// hand or by the terminal).
    var nameInTitle: NameInTitle? = nil

    struct NameInTitle {
        var prefix = ""
        var suffix = ""
        static let plain = NameInTitle()
    }

    typealias Hop = ConnectionHop
}

/// External tool: a command line with macros (%Host%, %Username%, %Port%, %Password%, %Domain%, %Name%).
struct ExternalTool: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var commandLine: String
}

/// A visible row in the flattened tree (carrying its depth for indentation).
struct FlatRow: Identifiable {
    let node: MRNGNode
    let depth: Int
    var id: String { node.id }
}

enum DropPos { case above, below, into }
struct DropIndicator: Equatable { let id: String; let pos: DropPos }
