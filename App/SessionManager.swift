// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import MRNGCore

/// On-disk record of the open sessions for a given file, so they can be
/// reopened on next launch. Stores only node IDs + panel — never passwords
/// (those are re-derived from the confCons file on restore).
struct SavedSessionState: Codable {
    struct Item: Codable {
        let nodeID: String
        let sftp: Bool
        let panel: String
    }
    let file: String
    let items: [Item]
    let selectedNodeID: String?
    let selectedSftp: Bool
    let selectedPanel: String?
}

/// Manages open tab/session lifecycle, panel selection, tab reordering, and session state persistence.
@MainActor
final class SessionManager {
    private(set) var endedSessions = Set<UUID>()
    private(set) var lastSelectedByPanel: [String: UUID] = [:]

    func markEnded(_ id: UUID) {
        endedSessions.insert(id)
    }

    func clearEnded(_ id: UUID) {
        endedSessions.remove(id)
    }

    func isEnded(_ id: UUID) -> Bool {
        endedSessions.contains(id)
    }

    func recordSelectedSession(_ id: UUID?, in sessions: [Session]) {
        guard let id, let session = sessions.first(where: { $0.id == id }) else { return }
        lastSelectedByPanel[session.panel] = id
    }

    func clearAll() {
        endedSessions.removeAll()
        lastSelectedByPanel.removeAll()
    }

    func kind(for node: MRNGNode) -> Session.Kind {
        switch node.protocolType {
        case "SSH1", "SSH2": return .ssh
        case "Telnet": return .telnet
        case "HTTP", "HTTPS": return .http
        case "RDP": return .rdp
        case "IntApp": return .externalApp
        default: return .unsupported
        }
    }

    func panels(in sessions: [Session]) -> [String] {
        var seen = Set<String>()
        var out: [String] = []
        for s in sessions where !seen.contains(s.panel) {
            seen.insert(s.panel)
            out.append(s.panel)
        }
        return out
    }

    func sessions(inPanel panel: String?, from sessions: [Session]) -> [Session] {
        sessions.filter { $0.panel == panel }
    }

    func adjacentSession(delta: Int, currentID: UUID?, in sessions: [Session]) -> Session? {
        let ordered = panels(in: sessions).flatMap { self.sessions(inPanel: $0, from: sessions) }
        guard !ordered.isEmpty else { return nil }
        let current = ordered.firstIndex { $0.id == currentID } ?? (delta > 0 ? -1 : 0)
        return ordered[((current + delta) % ordered.count + ordered.count) % ordered.count]
    }

    func preferredSessionID(forPanel panel: String, in sessions: [Session]) -> UUID? {
        let inPanel = sessions.filter { $0.panel == panel }
        if let remembered = lastSelectedByPanel[panel], inPanel.contains(where: { $0.id == remembered }) {
            return remembered
        }
        return inPanel.first?.id
    }

    func closeSession(
        _ id: UUID,
        sessions: inout [Session],
        selectedSessionID: inout UUID?,
        selectedPanel: inout String?
    ) {
        endedSessions.remove(id)
        sessions.removeAll { $0.id == id }
        if selectedSessionID == id {
            let inPanel = sessions.last { $0.panel == selectedPanel }
            let next = inPanel ?? sessions.last
            selectedSessionID = next?.id
            selectedPanel = next?.panel
        }
    }

    func reorderTabs(
        draggedID: UUID?,
        targetID: UUID?,
        before: Bool,
        sessions: inout [Session]
    ) {
        guard let dragged = draggedID, let target = targetID, dragged != target,
              let from = sessions.firstIndex(where: { $0.id == dragged }),
              let targetIdx = sessions.firstIndex(where: { $0.id == target }),
              sessions[from].panel == sessions[targetIdx].panel else { return }
        let moved = sessions.remove(at: from)
        guard var insert = sessions.firstIndex(where: { $0.id == target }) else {
            sessions.insert(moved, at: min(from, sessions.count))
            return
        }
        if !before { insert += 1 }
        sessions.insert(moved, at: insert)
    }

    static func sessionsKey(for path: String) -> String {
        "openSessions:" + path
    }

    func persist(
        sessions: [Session],
        selectedSessionID: UUID?,
        selectedPanel: String?,
        filePath: String?,
        enabled: Bool
    ) {
        guard enabled, let file = filePath else {
            if let file = filePath {
                UserDefaults.standard.removeObject(forKey: Self.sessionsKey(for: file))
            }
            return
        }
        let restorable: Set<Session.Kind> = [.ssh, .telnet, .http, .rdp, .sftp]
        let open = sessions.filter { restorable.contains($0.kind) && !$0.temporary }
        let items = open.map {
            SavedSessionState.Item(nodeID: $0.node.id, sftp: $0.kind == .sftp, panel: $0.panel)
        }
        let sel = sessions.first { $0.id == selectedSessionID }
        let state = SavedSessionState(
            file: file,
            items: items,
            selectedNodeID: sel.map { $0.node.id },
            selectedSftp: sel?.kind == .sftp,
            selectedPanel: selectedPanel
        )
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.sessionsKey(for: file))
        }
    }

    func loadSavedState(for filePath: String) -> SavedSessionState? {
        var blob = UserDefaults.standard.data(forKey: Self.sessionsKey(for: filePath))
        if blob == nil {
            if let legacy = UserDefaults.standard.data(forKey: "openSessions"),
               let state = try? JSONDecoder().decode(SavedSessionState.self, from: legacy),
               state.file == filePath {
                blob = legacy
                UserDefaults.standard.removeObject(forKey: "openSessions")
            }
        }
        guard let data = blob,
              let state = try? JSONDecoder().decode(SavedSessionState.self, from: data),
              state.file == filePath else { return nil }
        return state
    }
}
