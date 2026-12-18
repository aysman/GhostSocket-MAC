// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import MRNGCore

struct ConnectionStatusBar: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject private var vault = VaultStore.shared
    @State private var flash: String?
    @State private var passwordRevealed = false

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            content
                .id("\(model.selectedNodeID ?? "")-\(model.treeVersion)-\(vault.credentials.count)-\(vault.isLocked)")
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topTrailing) {
                    if let f = flash {
                        Text(f).font(.caption2).foregroundStyle(.green)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(.bar, in: Capsule())
                            .padding(.top, 4).padding(.trailing, 8)
                    }
                }
                .background(.bar)
        }
        .onChange(of: model.selectedNodeID) { _, _ in
            passwordRevealed = model.showPasswordPlain
        }
        .onAppear {
            passwordRevealed = model.showPasswordPlain
        }
    }

    @ViewBuilder private var content: some View {
        if let node = model.node(byID: model.selectedNodeID), !node.isContainer {
            VStack(alignment: .leading, spacing: 5) {
                nameRow(node)
                hostRow(node)
                readOnlyRow("person", t("StatusBar.User"), value: node.username,
                            sourceHint: credentialSourceHint(node))
                if !node.domain.isEmpty {
                    readOnlyRow("building.2", t("StatusBar.Domain"), value: node.domain,
                                sourceHint: credentialSourceHint(node))
                }
                passwordRow(node)
            }
        } else if let node = model.node(byID: model.selectedNodeID), node.isContainer {
            nameRow(node, trailing: String(format: t("StatusBar.Elements"), node.children.count))
        } else {
            HStack {
                Image(systemName: "rectangle.dashed").foregroundStyle(.secondary)
                Text(t("StatusBar.NoSelection")).foregroundStyle(.secondary).font(.callout)
                Spacer()
            }
        }
    }

    private func credentialSourceHint(_ node: MRNGNode) -> String {
        if let src = node.resolvedVaultSourceNode {
            return src.id == node.id
                ? "Magazyn haseł"
                : "Magazyn haseł (dziedziczone z: \(src.name))"
        }
        if node.attributes["InheritPassword"] == "true" || node.attributes["InheritUsername"] == "true" {
            return t("StatusBar.InheritedHint")
        }
        return ""
    }

    @ViewBuilder private func nameRow(_ node: MRNGNode, trailing: String? = nil) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 4) {
                NodeIconView(node: node).frame(width: 13, height: 13)
                Text(t("Editor.Field.Name")).font(.caption).foregroundStyle(.secondary)
                    .frame(width: 62, alignment: .leading)
            }
            Text(node.name)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.tail)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            if let trailing {
                Text(trailing).font(.caption).foregroundStyle(.secondary).fixedSize()
            }
            copyButton(t("Editor.Field.Name"), node.name)
        }
    }

    @ViewBuilder private func hostRow(_ node: MRNGNode) -> some View {
        let hostVal = hostString(node)
        HStack(spacing: 6) {
            rowLabel("network", t("StatusBar.Host"))
            Text(hostVal.isEmpty ? "—" : hostVal)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(hostVal.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
            Spacer(minLength: 4)
            copyButton(t("StatusBar.Host"), hostVal)
        }
    }

    @ViewBuilder private func readOnlyRow(_ icon: String, _ label: String, value: String, sourceHint: String) -> some View {
        HStack(spacing: 6) {
            rowLabel(icon, label)
            Text(value.isEmpty ? "—" : value)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(value.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(sourceHint)
            Spacer(minLength: 4)
            copyButton(label, value)
        }
    }

    @ViewBuilder private func passwordRow(_ node: MRNGNode) -> some View {
        let currentPassword = model.decryptedPassword(for: node)
        let masked = currentPassword.isEmpty ? "—" : "••••••••"
        HStack(spacing: 6) {
            rowLabel("key", t("StatusBar.Pass"))
            Text(passwordRevealed ? (currentPassword.isEmpty ? "—" : currentPassword) : masked)
                .font(.system(.callout, design: .monospaced))
                .foregroundStyle(currentPassword.isEmpty ? .secondary : .primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .textSelection(.enabled)
                .help(credentialSourceHint(node))
            Spacer(minLength: 4)
            if !currentPassword.isEmpty {
                Button { passwordRevealed.toggle() } label: {
                    Image(systemName: passwordRevealed ? "eye.slash" : "eye").font(.caption)
                }
                .buttonStyle(.borderless)
                .help(t(passwordRevealed ? "Editor.HidePassword" : "Editor.ShowPassword"))
            }
            copyButton(t("StatusBar.Pass"), currentPassword, isSecret: true)
        }
    }

    private func rowLabel(_ icon: String, _ text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon).frame(width: 13).foregroundStyle(.secondary).font(.caption)
            Text(text).font(.caption).foregroundStyle(.secondary)
                .frame(width: 62, alignment: .leading)
        }
    }

    @ViewBuilder private func copyButton(_ label: String, _ value: String, isSecret: Bool = false) -> some View {
        if !value.isEmpty {
            Button {
                if isSecret {
                    _ = SecurePasteboard.copySecret(value)
                } else {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(value, forType: .string)
                }
                let msg = String(format: t("StatusBar.Copied"), label)
                flash = msg
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
                    if flash == msg { flash = nil }
                }
            } label: {
                Image(systemName: "doc.on.doc").font(.caption)
            }
            .buttonStyle(.borderless)
            .help(String(format: t("StatusBar.CopyHint"), label.lowercased()))
        }
    }

    private func hostString(_ node: MRNGNode) -> String {
        let h = node.hostname
        return h.isEmpty ? "" : "\(h):\(node.port)"
    }
}
