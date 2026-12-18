// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import AppKit
import MRNGCore

extension AppModel {
    // MARK: - Move to / Copy to a folder

    /// Folders a node may be sent to: every container in the tree except the node itself
    /// and anything beneath it, since a folder cannot become its own ancestor.
    func destinationFolders(excluding node: MRNGNode) -> [MRNGNode] {
        (doc?.roots ?? []).filter { $0.isContainer && $0 !== node && !$0.isDescendant(of: node) }
    }

    /// Child folders of a folder, filtered the same way.
    func destinationFolders(under parent: MRNGNode, excluding node: MRNGNode) -> [MRNGNode] {
        parent.children.filter { $0.isContainer && $0 !== node && !$0.isDescendant(of: node) }
    }

    /// Move a node to the end of a folder, or to the end of the root when folder is nil.
    func move(_ node: MRNGNode, toFolder folder: MRNGNode?) {
        guard folder !== node.parent else { return }
        _ = moveNode(node, into: folder, at: nil)
        selectedNodeID = node.id
    }

    /// Copy a node into a folder. The copy keeps its name — a different folder has no
    /// clash to resolve — and only takes a suffix when the destination already holds one
    /// by that name, which is what copying into the node's own folder amounts to.
    func copy(_ node: MRNGNode, toFolder folder: MRNGNode?) {
        let siblings = folder.map { $0.children } ?? (doc?.roots ?? [])
        let taken = Set(siblings.map(\.name))
        var name = node.name
        if taken.contains(name) {
            name = String(format: t("Connection.CopyNameFormat"), node.name)
            var n = 2
            while taken.contains(name) {
                name = String(format: t("Connection.CopyNameNumberedFormat"), node.name, n)
                n += 1
            }
        }
        let copied = node.deepCopy(name: name)
        if let folder {
            folder.addChild(copied)
            expandedIDs.insert(folder.id)
        } else {
            copied.parent = nil
            doc?.roots.append(copied)
        }
        if copied.isContainer { expandedIDs.insert(copied.id) }
        selectedNodeID = copied.id
        markDirty()
    }

    func duplicateName(for node: MRNGNode) -> String {
        let base = String(format: t("Connection.CopyNameFormat"), node.name)
        let siblingNames: Set<String>
        if let parent = node.parent {
            siblingNames = Set(parent.children.map(\.name))
        } else {
            siblingNames = Set(doc?.roots.map(\.name) ?? [])
        }
        guard siblingNames.contains(base) else { return base }
        var index = 2
        while true {
            let candidate = String(format: t("Connection.CopyNameNumberedFormat"), node.name, index)
            if !siblingNames.contains(candidate) { return candidate }
            index += 1
        }
    }

    func insertNew(_ node: MRNGNode) {
        if let parent = targetContainer() {
            node.inheritAllSettingsFromParent()
            parent.addChild(node)
            expandedIDs.insert(parent.id)
        } else {
            doc?.roots.append(node) // new root node: keep independent defaults
        }
        selectedNodeID = node.id
        markDirty()
    }

    func deleteNode(_ node: MRNGNode) {
        // Close any open sessions on this node or any of its descendants.
        let ids = Set([node] + descendants(of: node))
        sessions.filter { ids.contains($0.node) }.forEach { closeSession($0.id) }
        if node.parent != nil {
            node.removeFromParent()
        } else {
            doc?.roots.removeAll { $0 === node }
        }
        if selectedNodeID == node.id { selectedNodeID = nil }
        markDirty()
    }

    func descendants(of node: MRNGNode) -> [MRNGNode] {
        var out: [MRNGNode] = []
        func walk(_ n: MRNGNode) { n.children.forEach { out.append($0); walk($0) } }
        walk(node)
        return out
    }

    /// Move `node` to `newParent` (or root, if nil) at the given index.
    /// Rejects moving into one of its own descendants.
    @discardableResult
    func moveNode(_ node: MRNGNode, into newParent: MRNGNode?, at index: Int?) -> Bool {
        if let newParent {
            guard newParent !== node, !newParent.isDescendant(of: node), newParent.isContainer else { return false }
            // A node sitting at the top level is in doc.roots and has no parent, so
            // addChild's own detach step finds nothing to detach and the node ends up in
            // both places at once — listed at the root and inside the folder.
            if node.parent == nil { doc?.roots.removeAll { $0 === node } }
            newParent.addChild(node, at: index)
            expandedIDs.insert(newParent.id)
        } else {
            node.removeFromParent()
            if let index, index >= 0, index <= (doc?.roots.count ?? 0) { doc?.roots.insert(node, at: index) }
            else { doc?.roots.append(node) }
        }
        markDirty()
        return true
    }

    /// Apply a move based on the drop indicator position.
    func performMove(draggedID: String, target: MRNGNode, pos: DropPos) {
        dropIndicator = nil
        guard let dragged = node(byID: draggedID), dragged !== target else { return }
        guard !target.isDescendant(of: dragged) else { return } // don't move a folder into itself
        switch pos {
        case .into:
            guard target.isContainer else { return }
            moveNode(dragged, into: target, at: nil)
        case .above, .below:
            moveNode(dragged, relativeTo: target, after: pos == .below)
        }
    }

    /// Insert `node` next to `ref` (above/below), inside ref's parent (or roots).
    func moveNode(_ node: MRNGNode, relativeTo ref: MRNGNode, after: Bool) {
        guard node !== ref else { return }
        let newParent = ref.parent
        if let newParent, newParent === node || newParent.isDescendant(of: node) { return }
        // Detach the node from its current location (parent or roots).
        node.removeFromParent()
        doc?.roots.removeAll { $0 === node }
        // Recompute ref's index after removal.
        if let newParent {
            let idx = newParent.children.firstIndex { $0 === ref } ?? newParent.children.count
            let insertAt = after ? idx + 1 : idx
            newParent.children.insert(node, at: min(insertAt, newParent.children.count))
            node.parent = newParent
        } else {
            let roots = doc?.roots ?? []
            let idx = roots.firstIndex { $0 === ref } ?? roots.count
            let insertAt = after ? idx + 1 : idx
            doc?.roots.insert(node, at: min(insertAt, doc?.roots.count ?? 0))
            node.parent = nil
        }
        markDirty()
    }

    /// Recursive alphabetical sort (flat): at every level everything sorts A-Z by name,
    /// folders and connections mixed together.
    func sortAlphabetical() {
        guard var d = doc else { return }
        func cmp(_ a: MRNGNode, _ b: MRNGNode) -> Bool {
            // caseInsensitiveCompare = ordinal (no locale) -> matches Windows sort order.
            a.name.caseInsensitiveCompare(b.name) == .orderedAscending
        }
        func sortNode(_ n: MRNGNode) {
            for c in n.children where c.isContainer { sortNode(c) }
            n.children.sort(by: cmp)
        }
        d.roots.forEach(sortNode)
        d.roots.sort(by: cmp)
        doc = d
        markDirty()
    }



    func save() {
        guard let doc, let url = fileURL else { return }
        if let err = DocumentStore.save(
            doc: doc,
            to: url,
            masterPassword: masterPassword,
            backupKeepCount: prefs.backupKeepCount
        ) {
            loadError = err
        } else {
            dirty = false
        }
    }

    func kind(for node: MRNGNode) -> Session.Kind {
        sessionManager.kind(for: node)
    }

    func sessionEnded(_ id: UUID) {
        sessionManager.markEnded(id)
    }

    func nodeRequiresUnlockedVault(_ node: MRNGNode) -> Bool {
        let ownUsesVault = !node.credentialID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let oobUsesVault = node.oobEnabled && !node.oobCredentialID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let hopUsesVault = node.jumpChain(resolve: { self.node(byID: $0) })
            .contains { !$0.credentialID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return (ownUsesVault || oobUsesVault || hopUsesVault) && VaultStore.shared.isLocked
    }

    func connect(_ node: MRNGNode) {
        guard !node.isContainer else { return }
        if nodeRequiresUnlockedVault(node) {
            pendingVaultUnlockNode = node
            return
        }
        // mRemoteNG's "external application": run the External Tool the connection names,
        // with the connection's macros. On Windows it may be docked into the tab; here it runs
        // in a terminal tab, like every external tool.
        if node.protocolType == "IntApp", let tool = externalTool(named: node.externalApp) {
            runTool(tool, on: node, title: node.name)
            return
        }
        // A tab of this connection that has died is brought back where it is, rather than
        // opening a second one beside it. A live tab is left alone: opening again while one
        // is connected still means another session.
        let wanted = kind(for: node)
        if let dead = sessions.first(where: { $0.node === node && $0.kind == wanted && sessionManager.isEnded($0.id) }) {
            reconnect(dead)
            return
        }
        let session = Session(
            title: node.name,
            kind: kind(for: node),
            node: node,
            password: decryptedPassword(for: node),
            panel: node.panel.isEmpty ? "General" : node.panel,
            gatewayPassword: decryptedGatewayPassword(for: node),
            hops: hops(for: node),
            oobEnabled: node.oobEnabled,
            oobUsername: node.oobUsername,
            oobPassword: decryptedOOBPassword(for: node)
        )
        open(session, nameInTitle: .plain)
    }

    /// Adds the tab and brings it forward.
    func open(_ session: Session, nameInTitle: Session.NameInTitle?) {
        var session = session
        session.nameInTitle = nameInTitle
        sessions.append(session)
        selectedSessionID = session.id
        selectedPanel = session.panel
    }

    /// Distinct panels (in first-seen order) among the currently open sessions.
    func panels() -> [String] {
        sessionManager.panels(in: sessions)
    }

    func sessions(inPanel panel: String?) -> [Session] {
        sessionManager.sessions(inPanel: panel, from: sessions)
    }
}
