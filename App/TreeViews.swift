// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import UniformTypeIdentifiers
import MRNGCore

struct ConnectedBadgeView: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(Color.green)
                .frame(width: 8, height: 8)
                .shadow(color: .black.opacity(0.3), radius: 0.5, x: 0, y: 0.5)
            Image(systemName: "play.fill")
                .resizable()
                .scaledToFit()
                .foregroundStyle(.white)
                .frame(width: 3.5, height: 3.5)
                .offset(x: 0.3)
        }
    }
}

struct ClassicToggleBox: View {
    let isExpanded: Bool
    let action: () -> Void
    
    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color(NSColor.textBackgroundColor))
                .frame(width: 9, height: 9)
                .border(Color.primary.opacity(0.25), width: 1)

            Rectangle()
                .fill(Color.primary.opacity(0.6))
                .frame(width: 5, height: 1)

            if !isExpanded {
                Rectangle()
                    .fill(Color.primary.opacity(0.6))
                    .frame(width: 1, height: 5)
            }
        }
        .frame(width: 16, height: 16)
        .contentShape(Rectangle())
        .onTapGesture {
            action()
        }
    }
}

struct TreeColumnView: View {
    let targetDepth: Int
    let rowHeight: CGFloat
    let type: ColumnType
    var isFirstRootAtDepth0: Bool = false
    
    enum ColumnType {
        case empty
        case vertical
        case parent(hasBelow: Bool)
        case leaf(hasBelow: Bool)
        case toggle(isExpanded: Bool, hasBelow: Bool, action: () -> Void)
    }
    
    private var lineColor: Color {
        Color.primary.opacity(0.18)
    }
    
    var body: some View {
        ZStack {
            switch type {
            case .empty:
                Color.clear
            case .vertical:
                Rectangle()
                    .fill(lineColor)
                    .frame(width: 1)
            case .parent(let hasBelow):
                if !isFirstRootAtDepth0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .top)
                }

                if hasBelow {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }

                if targetDepth >= 0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 8, height: 1)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            case .leaf(let hasBelow):

                if !isFirstRootAtDepth0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .top)
                }

                if hasBelow {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }

                Rectangle()
                    .fill(lineColor)
                    .frame(width: 12, height: 1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .offset(x: 8)
            case .toggle(let isExpanded, let hasBelow, let action):

                if !isFirstRootAtDepth0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .top)
                }

                if hasBelow {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 1, height: rowHeight / 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }

                if targetDepth > 0 {
                    Rectangle()
                        .fill(lineColor)
                        .frame(width: 8, height: 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                
                ClassicToggleBox(isExpanded: isExpanded, action: action)
            }
        }
        .frame(width: 16)
        .frame(height: rowHeight)
    }
}


/// One level of the Move to / Copy to cascade: the destination itself, then a submenu per
/// child folder. Recursive, so the menu has the shape of the tree and each level stays
/// short however deep the tree gets.
///
/// The recursion goes through AnyView on purpose. A view whose body mentions its own type
/// has no finite type for the compiler to infer; erasing the child breaks that cycle, and
/// a context menu is nowhere near hot enough for the box to matter.
struct FolderDestinationMenu: View {
    @EnvironmentObject var model: AppModel
    /// The node being sent somewhere.
    let node: MRNGNode
    /// Where this level of the menu points; nil is the root of the tree.
    let folder: MRNGNode?
    let isCopy: Bool

    private var children: [MRNGNode] {
        guard let folder else { return model.destinationFolders(excluding: node) }
        return model.destinationFolders(under: folder, excluding: node)
    }

    /// Moving a node into the folder it already sits in is not a move. Copying into it is
    /// perfectly meaningful, though — that is what duplicating is.
    private var alreadyHere: Bool { !isCopy && folder === node.parent }

    var body: some View {
        Button(label) { apply() }
            .disabled(alreadyHere)
        if !children.isEmpty {
            Divider()
            ForEach(children, id: \.id) { child in
                Menu(child.name) {
                    AnyView(FolderDestinationMenu(node: node, folder: child, isCopy: isCopy))
                }
            }
        }
    }

    private var label: String {
        if folder == nil { return t(isCopy ? "Context.CopyToRoot" : "Context.MoveToRoot") }
        return t(isCopy ? "Context.CopyHere" : "Context.MoveHere")
    }

    private func apply() {
        if isCopy { model.copy(node, toFolder: folder) }
        else { model.move(node, toFolder: folder) }
    }
}

struct TreeRow: View {
    @EnvironmentObject var model: AppModel
    let row: FlatRow
    @State private var hovering = false
    @State private var rowHeight: CGFloat = 26

    private var isDropInto: Bool {
        model.dropIndicator?.id == row.node.id && model.dropIndicator?.pos == .into
    }
    private var rowFill: Color {
        if model.selectedNodeID == row.node.id { return Color.accentColor.opacity(0.22) }
        if isDropInto { return Color.accentColor.opacity(0.30) }
        if hovering { return Color.primary.opacity(0.07) }
        return .clear
    }

    var body: some View {
        let node = row.node
        HStack(spacing: 0) {
            // Tree guide lines (like mRemoteNG on Windows).
            ForEach(0...row.depth, id: \.self) { i in
                let isFirstRootAtDepth0 = (i == 0 && row.node.id == model.doc?.roots.first?.id)
                if i < row.depth {
                    let hasBelow = hasSubsequentSiblings(for: node, atDepth: i, currentDepth: row.depth, doc: model.doc)
                    TreeColumnView(targetDepth: i, rowHeight: CGFloat(model.rowHeight), type: hasBelow ? .vertical : .empty, isFirstRootAtDepth0: isFirstRootAtDepth0)
                } else {
                    let hasBelow = hasSubsequentSiblings(for: node, atDepth: i, currentDepth: row.depth, doc: model.doc)
                    if node.isContainer {
                        TreeColumnView(targetDepth: i, rowHeight: CGFloat(model.rowHeight), type: .toggle(isExpanded: model.expandedIDs.contains(node.id), hasBelow: hasBelow) {
                            model.toggleExpanded(node.id)
                        }, isFirstRootAtDepth0: isFirstRootAtDepth0)
                    } else {
                        TreeColumnView(targetDepth: i, rowHeight: CGFloat(model.rowHeight), type: .leaf(hasBelow: hasBelow), isFirstRootAtDepth0: isFirstRootAtDepth0)
                    }
                }
            }
            
            NodeRow(node: node)
                .padding(.leading, 4)
            
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: model.rowHeight)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(rowFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.accentColor, lineWidth: isDropInto ? 1.5 : 0)
                )
        )
        .background(
            GeometryReader { g in
                Color.clear.onAppear { rowHeight = g.size.height }
                    .onChange(of: g.size.height) { _, h in rowHeight = h }
            }
        )
        .overlay(alignment: .top) {
            if model.dropIndicator?.id == node.id && model.dropIndicator?.pos == .above {
                insertionLine
            }
        }
        .overlay(alignment: .bottom) {
            if model.dropIndicator?.id == node.id && model.dropIndicator?.pos == .below {
                insertionLine
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .onTapGesture(count: 2) {
            model.selectedNodeID = node.id
            if node.isContainer { model.toggleExpanded(node.id) }
            else { model.connect(node) }
        }
        .onTapGesture(count: 1) { model.selectedNodeID = node.id }
        .contextMenu {
            Button(t("Context.Edit")) {
                model.selectedNodeID = node.id
                model.editorVisible = true
            }
            .keyboardShortcut(.return)
            Divider()
            if !node.isContainer {
                Button(t("Context.Connect")) { model.connect(node) }
                if node.protocolType.hasPrefix("SSH") {
                    Button(t("Context.SFTP")) { model.openSFTP(node) }
                }
                if !model.externalTools.isEmpty {
                    Menu(t("Context.ExternalToolsSubmenu")) {
                        ForEach(model.externalTools) { tool in
                            Button(tool.name) { model.runTool(tool, on: node) }
                        }
                    }
                }
                Divider()
            }
            Menu(t("Context.MoveTo")) {
                FolderDestinationMenu(node: node, folder: nil, isCopy: false)
            }
            Menu(t("Context.CopyTo")) {
                FolderDestinationMenu(node: node, folder: nil, isCopy: true)
            }
            Divider()
            Menu(t("Context.NewConnectionHere")) {
                Button("RDP") { model.selectedNodeID = node.id; model.addConnection(protocolType: "RDP") }
                Button("SSH2") { model.selectedNodeID = node.id; model.addConnection(protocolType: "SSH2") }
                Button("Telnet") { model.selectedNodeID = node.id; model.addConnection(protocolType: "Telnet") }
                Button("HTTP") { model.selectedNodeID = node.id; model.addConnection(protocolType: "HTTP") }
                Button("HTTPS") { model.selectedNodeID = node.id; model.addConnection(protocolType: "HTTPS") }
                Button("External App (IntApp)") { model.selectedNodeID = node.id; model.addConnection(protocolType: "IntApp") }
            }
            Button(t("Context.NewFolderHere")) { model.selectedNodeID = node.id; model.addFolder() }
            Button(t("Context.Duplicate")) { model.duplicateNode(node) }
            Divider()
            Button(t("Context.Delete"), role: .destructive) { model.pendingDelete = node }
        }
        .onDrag {
            NSItemProvider(object: node.id as NSString)
        } preview: {
            HStack(spacing: 6) {
                Image(systemName: node.iconInfo.symbol).foregroundStyle(node.iconInfo.color)
                Text(node.name)
            }
            .padding(8)
            .background(.regularMaterial)
            .clipShape(RoundedRectangle(cornerRadius: 6))
        }
        .onDrop(of: [.text], delegate: RowDropDelegate(node: node, rowHeight: rowHeight, model: model))
    }

    private var insertionLine: some View {
        Rectangle()
            .fill(Color.accentColor)
            .frame(height: 2)
            .overlay(alignment: .leading) {
                Circle().fill(Color.accentColor).frame(width: 6, height: 6).offset(x: -2)
            }
            .padding(.leading, CGFloat(row.depth) * 16 + 18)
            .allowsHitTesting(false)
    }

    private func hasSubsequentSiblings(for node: MRNGNode, atDepth targetDepth: Int, currentDepth: Int, doc: ConfCons?) -> Bool {
        guard let doc = doc else { return false }
        var cur = node
        var d = currentDepth
        while d > targetDepth {
            guard let p = cur.parent else { return false }
            cur = p
            d -= 1
        }
        
        if let parent = cur.parent {
            if let idx = parent.children.firstIndex(where: { $0 === cur }) {
                return idx < parent.children.count - 1
            }
        } else {
            if let idx = doc.roots.firstIndex(where: { $0 === cur }) {
                return idx < doc.roots.count - 1
            }
        }
        return false
    }
}

/// Drop with positioning (above / below / into folder) based on cursor location.
struct RowDropDelegate: DropDelegate {
    let node: MRNGNode
    let rowHeight: CGFloat
    let model: AppModel

    func validateDrop(info: DropInfo) -> Bool { info.hasItemsConforming(to: [.text]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        let y = info.location.y
        let pos: DropPos
        if node.isContainer {
            if y < rowHeight * 0.25 { pos = .above }
            else if y > rowHeight * 0.75 { pos = .below }
            else { pos = .into }
        } else {
            pos = y < rowHeight * 0.5 ? .above : .below
        }
        model.setDropIndicator(DropIndicator(id: node.id, pos: pos))
        return DropProposal(operation: .move) // cursor "mutare", nu "+"
    }

    func dropExited(info: DropInfo) {
        if model.dropIndicator?.id == node.id { model.clearDropIndicator() }
    }

    func performDrop(info: DropInfo) -> Bool {
        let pos = model.dropIndicator?.pos ?? .into
        model.clearDropIndicator()
        guard let provider = info.itemProviders(for: [.text]).first else { return false }
        let target = node
        provider.loadObject(ofClass: NSString.self) { obj, _ in
            guard let idStr = obj as? String else { return }
            DispatchQueue.main.async {
                model.performMove(draggedID: idStr, target: target, pos: pos)
            }
        }
        return true
    }
}

/// Icon for a node: folder for containers, the real mRemoteNG icon per the Icon attribute,
/// falling back to an SF Symbol based on the protocol.
struct NodeIconView: View {
    // Pass values (not the node object) so SwiftUI re-renders on icon change.
    let isContainer: Bool
    let iconName: String
    let fallbackSymbol: String
    let fallbackColor: Color

    init(node: MRNGNode) {
        isContainer = node.isContainer
        iconName = node.icon
        let info = node.iconInfo
        fallbackSymbol = info.symbol
        fallbackColor = info.color
    }

    var body: some View {
        if isContainer {
            Image(systemName: "folder.fill").resizable().scaledToFit().foregroundStyle(Color.accentColor)
        } else if let img = IconLibrary.image(iconName) {
            Image(nsImage: img).resizable().interpolation(.high).scaledToFit()
        } else {
            Image(systemName: fallbackSymbol).resizable().scaledToFit().foregroundStyle(fallbackColor)
        }
    }
}

struct NodeRow: View {
    @EnvironmentObject var model: AppModel
    let node: MRNGNode
    
    private var isConnected: Bool {
        model.sessions.contains { $0.node.id == node.id }
    }
    
    var body: some View {
        HStack(spacing: 6) {
            NodeIconView(node: node)
                .frame(width: 16, height: 16)
                .overlay(alignment: .bottomTrailing) {
                    if isConnected {
                        // Keep the badge inside the icon's 16x16 footprint so it
                        // never gets clipped or overlaps the next row at small
                        // row heights.
                        ConnectedBadgeView()
                    }
                }
            Text(node.name)
                .font(.system(size: model.uiFontSize))
                .lineLimit(1)
            if !node.isContainer && model.showProtocol {
                Spacer(minLength: 4)
                Text(node.protocolType)
                    .font(.system(size: max(9, model.uiFontSize - 4)))
                    .foregroundStyle(.secondary)
            }
        }
    }
}
