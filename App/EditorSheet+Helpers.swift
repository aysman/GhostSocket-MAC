// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import MRNGCore

extension EditorSheet {
    /// Shows effective inherited values, but writes an explicit local override.
    /// A conventional inherited port follows a manual protocol change; a custom inherited
    /// port such as 2222 remains inherited and is never replaced with 22.
    func protocolBinding(_ node: MRNGNode) -> Binding<String> {
        Binding(
            get: {
                node.attributes["InheritProtocol"] == "true"
                    ? (node.resolved("Protocol", inheritKey: "InheritProtocol") ?? "RDP")
                    : (node.attributes["Protocol"] ?? "RDP")
            },
            set: { newProtocol in
                let oldProtocol = node.resolved(
                    "Protocol",
                    inheritKey: "InheritProtocol"
                ) ?? "RDP"
                let effectivePort = node.resolved(
                    "Port",
                    inheritKey: "InheritPort"
                ) ?? ""
                let portWasInherited = node.attributes["InheritPort"] == "true"
                let oldDefault = MRNGNode.defaultPort(for: oldProtocol).map(String.init)

                node.attributes["Protocol"] = newProtocol
                node.attributes["InheritProtocol"] = "false"

                if let newDefault = MRNGNode.defaultPort(for: newProtocol),
                   effectivePort.isEmpty || effectivePort == oldDefault {
                    node.attributes["Port"] = String(newDefault)
                    node.attributes["InheritPort"] = "false"
                } else if !portWasInherited,
                          effectivePort.isEmpty {
                    node.attributes["Port"] = MRNGNode.defaultPort(for: newProtocol)
                        .map(String.init) ?? ""
                }

                model.markDirty()
            }
        )
    }

    func portBinding(_ node: MRNGNode) -> Binding<String> {
        Binding(
            get: {
                node.attributes["InheritPort"] == "true"
                    ? (node.resolved("Port", inheritKey: "InheritPort") ?? "")
                    : (node.attributes["Port"] ?? "")
            },
            set: { value in
                let normalized = value.filter(\.isNumber)
                node.attributes["Port"] = normalized
                node.attributes["InheritPort"] = "false"
                model.markDirty()
            }
        )
    }

    /// When inheritance is turned off, keep the value that was visible a moment earlier.
    /// This prevents factory defaults such as RDP/3389 from resurfacing unexpectedly.
    func materializeInheritedValue(
        _ node: MRNGNode,
        key: String,
        inheritKey: String
    ) {
        guard node.attributes[inheritKey] == "false" else { return }
        let inherited = node.parent?.resolved(key, inheritKey: inheritKey)
        if let inherited {
            node.attributes[key] = inherited
        }
        model.markDirty()
    }

    func isSSH(_ node: MRNGNode) -> Bool {
        node.protocolType == "SSH1" || node.protocolType == "SSH2"
    }

    @ViewBuilder
    func sshKeyRow(_ node: MRNGNode) -> some View {
        let inherited = node.attributes[MRNGNode.inheritSshKeyPathAttribute] == "true"
        let resolvedKeyPath = node.sshKeyPath
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                label(t("Editor.Field.SSHPrivateKey"))
                TextField(t("Editor.SSHPrivateKeyPlaceholder"), text: attr(node, MRNGNode.sshKeyPathAttribute))
                    .textFieldStyle(.roundedBorder)
                    .disabled(inherited)
                    .opacity(inherited ? 0.45 : 1)
                Button(t("Editor.Browse")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    panel.showsHiddenFiles = true
                    let sshDir = URL(fileURLWithPath: (NSHomeDirectory() as NSString).appendingPathComponent(".ssh"))
                    if FileManager.default.fileExists(atPath: sshDir.path) {
                        panel.directoryURL = sshDir
                    }
                    if panel.runModal() == .OK, let url = panel.url {
                        let home = NSHomeDirectory()
                        let path = url.path.hasPrefix(home + "/")
                            ? "~" + String(url.path.dropFirst(home.count))
                            : url.path
                        node.attributes[MRNGNode.sshKeyPathAttribute] = path
                        model.markDirty()
                    }
                }
                .disabled(inherited)
                if node.parent != nil {
                    inheritToggle(node, MRNGNode.sshKeyPathAttribute, MRNGNode.inheritSshKeyPathAttribute) {
                        materializeInheritedValue(
                            node,
                            key: MRNGNode.sshKeyPathAttribute,
                            inheritKey: MRNGNode.inheritSshKeyPathAttribute
                        )
                    }
                }
            }
            if !resolvedKeyPath.isEmpty {
                sshKeyPermissionWarning(path: resolvedKeyPath)
            }
        }
    }

    @ViewBuilder
    func sshKeyPermissionWarning(path: String) -> some View {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) {
            Text(t("Editor.SSHKeyMissing"))
                .font(.caption)
                .foregroundStyle(.orange)
        } else if let attrs = try? fm.attributesOfItem(atPath: path),
                  let perms = attrs[.posixPermissions] as? NSNumber,
                  (perms.uint16Value & 0o077) != 0 {
            HStack(spacing: 8) {
                Text(String(format: t("Editor.SSHKeyPermissionsTooOpen"), perms.uint16Value))
                    .font(.caption)
                    .foregroundStyle(.orange)
                Button(t("Editor.SSHKeyFixPermissions")) {
                    try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: path)
                    model.markDirty()
                }
                .controlSize(.small)
            }
        }
    }

    /// Connections offered as this one's jump host: every ssh connection in the file except
    /// itself, and except any that would already have to be reached through it — choosing
    /// one of those closes a loop, and a loop has no first machine to dial.
    func jumpCandidates(for node: MRNGNode) -> [MRNGNode] {
        guard let doc = model.doc else { return [] }
        return doc.allNodes()
            .filter { !$0.isContainer && isSSH($0) && $0 !== node }
            .filter { candidate in
                !candidate.jumpChain(resolve: { model.node(byID: $0) }).contains { $0 === node }
            }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Name plus host: two bastions are often named alike, and the address is what tells
    /// them apart.
    func jumpCandidateLabel(_ node: MRNGNode) -> String {
        node.hostname.isEmpty ? node.name : "\(node.name) — \(node.hostname)"
    }

    func jumpBinding(_ node: MRNGNode) -> Binding<String> {
        Binding(
            get: { node.jumpConnectionID },
            set: { value in
                // Cleared means the attribute goes away rather than being written empty, so
                // a file that never used a jump host still saves exactly as it loaded.
                if value.isEmpty { node.attributes.removeValue(forKey: MRNGNode.jumpConnectionAttribute) }
                else { node.attributes[MRNGNode.jumpConnectionAttribute] = value }
                model.markDirty()
            })
    }

    /// Spell the whole route out. A chain of two is easy to build and hard to picture, and
    /// a jump host whose connection was deleted silently leaves this one direct — which the
    /// caption is the only place to notice.
    func jumpHint(_ node: MRNGNode) -> String {
        let chain = node.jumpChain(resolve: { model.node(byID: $0) })
        guard !chain.isEmpty else {
            return node.jumpConnectionID.isEmpty ? t("Editor.JumpHostNone") : t("Editor.JumpHostMissing")
        }
        let route = (chain.map(\.name) + [node.name]).joined(separator: " → ")
        return String(format: t("Editor.JumpHostChain"), route)
    }

    /// The folder actually in effect for this node: its own (or inherited) value first,
    /// otherwise the app-wide fallback from Settings.
    func sharedFolderLabel(_ node: MRNGNode) -> String {
        let own = node.redirectDiskDrivesCustom
        if !own.isEmpty {
            return (own as NSString).abbreviatingWithTildeInPath
        }
        let fallback = (UserDefaults.standard.string(forKey: "sharedFolderPath") ?? "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if MRNGNode.isValidPosixSharedFolderPath(fallback) {
            let expanded = (fallback as NSString).expandingTildeInPath
            return (expanded as NSString).abbreviatingWithTildeInPath
        }
        return t("Settings.SharedFolderNone")
    }

    /// Caption under the toggle: name the folder that would really be shared, so enabling
    /// this never looks like it exposes the whole Mac.
    func sharedFolderHint(_ node: MRNGNode) -> String {
        let own = node.redirectDiskDrivesCustom
        let fallback = UserDefaults.standard.string(forKey: "sharedFolderPath") ?? ""
        let effective = own.isEmpty ? fallback : own
        if effective.isEmpty { return t("Editor.RedirectDiskDrivesNoFolder") }
        let shown = (effective as NSString).abbreviatingWithTildeInPath
        return own.isEmpty
            ? String(format: t("Editor.RedirectDiskDrivesFallback"), shown)
            : String(format: t("Editor.RedirectDiskDrivesFolder"), shown)
    }

    // MARK: - Helpers

    func sectionTitle(_ s: String) -> some View {
        Text(s).font(.subheadline).bold().foregroundStyle(.secondary)
    }

    func label(_ s: String) -> some View {
        Text(s)
            .font(.callout)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 140, alignment: .trailing)
            .foregroundStyle(.secondary)
    }

    func field(_ lbl: String, _ binding: Binding<String>) -> some View {
        HStack(spacing: 8) {
            label(lbl)
            TextField("", text: binding).textFieldStyle(.roundedBorder).frame(maxWidth: .infinity)
            Spacer()
        }
    }

    /// Text field paired with an "inherit from the parent folder" checkbox. While
    /// inheriting, the field shows the folder's value and is read-only — that is how one
    /// credential set gets reused by every connection under a folder: set it once on the
    /// folder, leave the children inheriting.
    @ViewBuilder func inheritableField(_ lbl: String, _ node: MRNGNode,
                                               _ key: String, _ inheritKey: String) -> some View {
        let inheriting = node.attributes[inheritKey] == "true"
        HStack(spacing: 8) {
            label(lbl)
            TextField("", text: Binding(
                get: {
                    inheriting ? (node.resolved(key, inheritKey: inheritKey) ?? "")
                               : (node.attributes[key] ?? "")
                },
                set: { v in
                    node.attributes[key] = v
                    node.attributes[inheritKey] = "false"
                    model.markDirty()
                }))
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 120, idealWidth: 190, maxWidth: 260)
                .disabled(inheriting)
                .foregroundStyle(inheriting ? .secondary : .primary)
            inheritToggle(node, key, inheritKey)
            Spacer()
        }
    }

    /// Checkbox driving `Inherit<X>`. It only flips the flag — the node's own value is
    /// never touched, so checking the box *ignores* the per-connection credential and
    /// unchecking it brings that same value back untouched.
    @ViewBuilder func inheritToggle(_ node: MRNGNode, _ key: String, _ inheritKey: String,
                                            onToggle: @escaping () -> Void = {}) -> some View {
        Toggle(t("Editor.Inherit"), isOn: Binding(
            get: { node.attributes[inheritKey] == "true" },
            set: { on in
                node.attributes[inheritKey] = on ? "true" : "false"
                model.markDirty()
                onToggle()
            }))
            .toggleStyle(.checkbox)
            .disabled(node.parent == nil)
            .help(node.parent == nil ? t("Editor.InheritNoParent") : t("Editor.InheritHelp"))
    }

    /// Boolean attribute stored as the "true"/"false" strings mRemoteNG writes. Shows the
    /// inherited value while inheriting; writing turns inheritance off, like the text fields.
    func boolAttr(_ node: MRNGNode, _ key: String, inherit: String) -> Binding<Bool> {
        Binding(
            get: {
                if node.attributes[inherit] == "true" {
                    return (node.resolved(key, inheritKey: inherit) ?? "false") == "true"
                }
                return node.attributes[key] == "true"
            },
            set: { on in
                node.attributes[key] = on ? "true" : "false"
                node.attributes[inherit] = "false"
                model.markDirty()
            })
    }

    func attr(_ node: MRNGNode, _ key: String, inherit: String? = nil) -> Binding<String> {
        Binding(
            get: { node.attributes[key] ?? "" },
            set: { v in
                // A single-line field, so a pasted line break has no meaning here — and for
                // the host it made a connection that silently went nowhere.
                node.attributes[key] = v.contains(where: \.isNewline)
                    ? v.components(separatedBy: .newlines).joined()
                    : v
                if let inherit { node.attributes[inherit] = "false" }
                model.markDirty()
            })
    }
}
