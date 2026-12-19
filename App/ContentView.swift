// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import MRNGCore
import UniformTypeIdentifiers

extension MRNGNode {
    var sfSymbol: String { iconInfo.symbol }

    /// Map an mRemoteNG icon name -> (SF Symbol, color). Falls back per-protocol.
    var iconInfo: (symbol: String, color: Color) {
        if isContainer { return ("folder.fill", .accentColor) }
        switch icon {
        case "Windows":                                     return ("pc", .blue)
        case "Linux":                                       return ("terminal", .teal)
        case "SSH", "Telnet":                               return ("terminal", .green)
        case "Switch", "Cisco Switch", "FortiSwitch", "Juniper Switch":
            return ("network", .indigo)
        case "Firewall", "Cisco ASA", "Cisco Firepower", "FortiGate FW", "Juniper FW", "Palo Alto FW", "Check Point FW":
            return ("flame", .red)
        case "Virtual Machine":                             return ("macwindow", .purple)
        case "Terminal Server", "RDP", "Remote Desktop":    return ("display", .blue)
        case "Router", "Cisco Router", "MikroTik":          return ("network", .green)
        case "Cisco", "Cisco Meraki", "Juniper", "F5 Load Balancer":
            return ("network", .blue)
        case "Cisco ISE", "Anti Virus":                     return ("shield", .green)
        case "Web Server", "HTTP", "HTTPS", "DNS":          return ("globe", .blue)
        case "DHCP":                                        return ("network", .teal)
        case "SFTP", "FTP":                                 return ("folder", .teal)
        case "VNC":                                         return ("rectangle.on.rectangle", .purple)
        case "ESX", "Proxmox":                              return ("square.stack.3d.up.fill", .orange)
        case "Zabbix":                                      return ("waveform.path.ecg", .red)
        case "OOB":                                         return ("cpu", .gray)
        case "Workstation":                                 return ("desktopcomputer", .gray)
        case "Database":                                    return ("cylinder.split.1x2", .brown)
        case "WiFi", "Aruba", "Ubiquiti":                   return ("wifi", .blue)
        default:                                            return protocolIcon
        }
    }

    private var protocolIcon: (symbol: String, color: Color) {
        switch protocolType {
        case "SSH1", "SSH2": return ("terminal", .green)
        case "Telnet":       return ("terminal", .orange)
        case "RDP":          return ("display", .blue)
        case "HTTP", "HTTPS":return ("globe", .blue)
        case "VNC":          return ("rectangle.on.rectangle", .purple)
        case "IntApp":       return ("app.badge", .gray)
        default:             return ("network", .secondary)
        }
    }
}

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var lang: LanguageManager

    var body: some View {
        NavigationSplitView(columnVisibility: $model.sidebarVisibility) {
            sidebar
                .frame(minWidth: 280)
        } detail: {
            detail
        }
        // The tab preview is drawn into this window rather than in a popover. A popover is a
        // window of its own that becomes key: the next click on a tab only brought this
        // window back, and the session lost the keyboard while it was open.
        .coordinateSpace(name: TabHoverPreview.space)
        .overlay(alignment: .topLeading) {
            if let preview = model.tabPreview {
                SessionPreviewView(sessionID: preview.id)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
                    .shadow(radius: 8, y: 2)
                    .offset(x: max(8, preview.anchor.minX), y: preview.anchor.maxY + 6)
                    .allowsHitTesting(false)
            }
        }
        // Customizable: every item carries a stable id, so macOS offers View > Customize
        // Toolbar and remembers what was put where, per window. The default layout is the
        // one that was hardcoded before, so nothing moves until it is moved on purpose.
        .toolbar(id: "main") {
            ToolbarItem(id: "newConnection", placement: .navigation) {
                Menu {
                    Button("RDP") { model.addConnection(protocolType: "RDP") }
                    Button("SSH2") { model.addConnection(protocolType: "SSH2") }
                    Button("Telnet") { model.addConnection(protocolType: "Telnet") }
                    Button("HTTP") { model.addConnection(protocolType: "HTTP") }
                    Button("HTTPS") { model.addConnection(protocolType: "HTTPS") }
                    Button("External App (IntApp)") { model.addConnection(protocolType: "IntApp") }
                } label: {
                    Label(t("Toolbar.NewConnection"), systemImage: "plus.rectangle")
                } primaryAction: {
                    model.addConnection(protocolType: "RDP")
                }
                .help(t("Toolbar.NewConnection"))
            }
            ToolbarItem(id: "newFolder", placement: .navigation) {
                Button { model.addFolder() } label: {
                    Label(t("Toolbar.NewFolder"), systemImage: "folder.badge.plus")
                }
                .help(t("Toolbar.NewFolder"))
            }
            ToolbarItem(id: "save", placement: .navigation) {
                Button { model.save() } label: {
                    Label(t("Toolbar.Save"),
                          systemImage: model.dirty ? "square.and.arrow.down.fill" : "square.and.arrow.down")
                }
                .help(t("Toolbar.Save"))
                .disabled(!model.dirty)
            }
            ToolbarItem(id: "sessionLog", placement: .navigation) {
                Menu {
                    Button {
                        NotificationCenter.default.post(name: .ghostSocketToggleSessionLog, object: nil)
                    } label: {
                        Label(
                            model.sessionLogActive ? "Stop Recording Log" : "Start Recording Log",
                            systemImage: model.sessionLogActive ? "stop.circle.fill" : "record.circle"
                        )
                    }
                    Divider()
                    Toggle("Timestamps", isOn: $model.sessionLogIncludeTimestamps)
                    Toggle("Mask Secrets", isOn: $model.sessionLogMaskSecrets)
                    if let url = model.sessionLogActiveURL {
                        Divider()
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        } label: {
                            Label("Reveal Log File in Finder", systemImage: "folder")
                        }
                    }
                } label: {
                    Label(
                        "Session Log",
                        systemImage: model.sessionLogActive ? "record.circle.fill" : "doc.text"
                    )
                }
                .help("Record Session Log")
                .disabled(model.selectedSessionID == nil || model.isMultiExecActive)
            }
            ToolbarItem(id: "multiExec", placement: .navigation) {
                Button {
                    model.isMultiExecPickerPresented = true
                } label: {
                    Label("MultiExec", systemImage: model.isMultiExecActive ? "square.grid.2x2.fill" : "square.grid.2x2")
                }
                .help("MultiExec (tile and control multiple sessions)")
            }
            ToolbarItem(id: "expandAll", placement: .navigation) {
                Button { model.expandAll() } label: {
                    Label(t("Toolbar.ExpandAll"), systemImage: "arrow.up.backward.and.arrow.down.forward")
                }
                .help(t("Toolbar.ExpandAll"))
            }
            ToolbarItem(id: "collapseAll", placement: .navigation) {
                Button { model.collapseAll() } label: {
                    Label(t("Toolbar.CollapseAll"), systemImage: "arrow.down.forward.and.arrow.up.backward")
                }
                .help(t("Toolbar.CollapseAll"))
            }
            ToolbarItem(id: "sort", placement: .navigation) {
                Button { model.sortAlphabetical() } label: {
                    Label(t("Toolbar.SortAlphabetical"), systemImage: "arrow.up.arrow.down")
                }
                .help(t("Toolbar.SortAlphabetical"))
            }
            ToolbarItem(id: "edit", placement: .navigation) {
                Button { if model.selectedNodeID != nil { model.editorVisible = true } } label: {
                    Label(t("Toolbar.EditSelected"), systemImage: "slider.horizontal.3")
                }
                .help(t("Toolbar.EditSelected"))
                .disabled(model.selectedNodeID == nil)
            }
        }
        // The window title is SwiftUI's to own. It used to be poked straight onto the
        // NSWindow from WindowChrome, which raced with this modifier — an empty title set
        // by SwiftUI could land after the file name and wipe it, which is exactly what
        // happened once every window started updating far more often.
        .navigationTitle(model.fileURL?.lastPathComponent ?? "GhostSocket")
        .navigationSubtitle(model.fileURL.map {
            ($0.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath
        } ?? "")
        // Gives the proxy icon, so Cmd- or right-clicking the title shows the full path —
        // the quick way to tell apart several confCons.xml files in different folders.
        .navigationDocument(model.fileURL ?? URL(fileURLWithPath: "/"))
        .id(lang.choice) // force whole tree rebuild on language switch
        .confirmationDialog(
            String(format: t("Delete.Title"), model.pendingDelete?.name ?? ""),
            isPresented: Binding(get: { model.pendingDelete != nil },
                                 set: { if !$0 { model.pendingDelete = nil } }),
            presenting: model.pendingDelete
        ) { node in
            Button(t("Delete.Confirm"), role: .destructive) { model.deleteNode(node); model.pendingDelete = nil }
            Button(t("Delete.Cancel"), role: .cancel) { model.pendingDelete = nil }
        } message: { node in
            Text(node.isContainer ? t("Delete.Folder") : t("Delete.Connection"))
        }
        // Locked file: ask for the passphrase before anything tries to use a password.
        .sheet(item: $model.needsMasterPassword) { url in
            UnlockSheet(fileURL: url).environmentObject(model)
        }
        .sheet(isPresented: $model.passwordManagerVisible) {
            PasswordManagerSheet().environmentObject(model)
        }
        .sheet(item: $model.pendingVaultUnlockNode) { node in
            VaultUnlockSheet(targetNode: node).environmentObject(model)
        }
        .sheet(isPresented: $model.editorVisible) {
            if let id = model.selectedNodeID, model.node(byID: id) != nil {
                EditorSheet(nodeID: id).environmentObject(model)
            } else {
                // Never present an empty sheet: without content it has no buttons and
                // can't be dismissed.
                VStack(spacing: 14) {
                    Text(t("Placeholder.SelectToEdit"))
                    Button(t("Delete.Cancel")) { model.editorVisible = false }
                        .keyboardShortcut(.cancelAction)
                }
                .padding(30)
            }
        }
    }

    @ViewBuilder private var sidebar: some View {
        if model.doc != nil {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    List {
                        ForEach(model.visibleRows()) { row in
                            TreeRow(row: row)
                                .listRowBackground(Color.clear)
                                .listRowInsets(EdgeInsets(top: 0, leading: 6, bottom: 0, trailing: 6))
                        }
                    }
                    .listStyle(.plain)
                    .scrollContentBackground(.hidden)
                    .environment(\.defaultMinListRowHeight, model.rowHeight)
                    // "Reveal in sidebar" sets scrollTarget; FlatRow.id is the node id, so
                    // the proxy can reach it. Cleared async so revealing the same node twice
                    // still registers as a change.
                    .onChange(of: model.scrollTarget) { _, target in
                        guard let target else { return }
                        withAnimation { proxy.scrollTo(target, anchor: .center) }
                        DispatchQueue.main.async { model.scrollTarget = nil }
                    }
                }
                .searchable(text: $model.searchText, placement: .sidebar, prompt: Text(t("Search.Placeholder")))
                .contextMenu {
                    Menu(t("Toolbar.NewConnection")) {
                        Button("RDP") { model.selectedNodeID = nil; model.addConnection(protocolType: "RDP") }
                        Button("SSH2") { model.selectedNodeID = nil; model.addConnection(protocolType: "SSH2") }
                        Button("Telnet") { model.selectedNodeID = nil; model.addConnection(protocolType: "Telnet") }
                        Button("HTTP") { model.selectedNodeID = nil; model.addConnection(protocolType: "HTTP") }
                        Button("HTTPS") { model.selectedNodeID = nil; model.addConnection(protocolType: "HTTPS") }
                        Button("External App (IntApp)") { model.selectedNodeID = nil; model.addConnection(protocolType: "IntApp") }
                    }
                    Button(t("Toolbar.NewFolder")) {
                        model.selectedNodeID = nil
                        model.addFolder()
                    }
                }
                .frame(maxHeight: .infinity)

                // Read-only status bar with Host/User/Pass + click-to-copy.
                ConnectionStatusBar()
            }
        } else {
            VStack(spacing: 8) {
                Image(systemName: "tray")
                    .font(.largeTitle).foregroundStyle(.secondary)
                Text(model.loadError ?? t("Placeholder.NoFile"))
                    .foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(t("Menu.NewFile")) { model.newDocumentPanel() }
                    Button(t("Menu.OpenFile")) { model.openFilePanel() }
                        .buttonStyle(.borderedProminent)
                }
            }
            .padding()
        }
    }

    @ViewBuilder private var detail: some View {
        VStack(spacing: 0) {
            if !model.sessions.isEmpty && !model.tabBarsHidden {
                // The panel switcher is where you are, not a tool, so it lives in the
                // content and not in the toolbar. It used to sit in the toolbar's principal
                // slot, and macOS folded it into the overflow chevron as soon as the other
                // items needed the room — with a dozen panels that was always — where it
                // rendered as one greyed-out name. A window with 54 tabs across 12 panels
                // then showed the two of the current panel and no way to the rest.
                PanelTabBar()
                    .disabled(model.isMultiExecActive)
                    .opacity(model.isMultiExecActive ? 0.45 : 1.0)
                Divider()
                SessionTabBar()
                    .disabled(model.isMultiExecActive)
                    .opacity(model.isMultiExecActive ? 0.45 : 1.0)
                Divider()
            }
            if model.isMultiExecActive {
                MultiExecGridView(model: model, fontSize: model.terminalFontSize)
                    .sheet(isPresented: $model.isMultiExecPickerPresented) {
                        MultiExecPickerSheet(model: model)
                    }
            } else {
                ZStack {
                    // Sessions stay alive in the hierarchy -> the ssh process doesn't restart when switching tabs.
                    ForEach(model.sessions) { session in
                        SessionView(session: session,
                                    isActive: session.id == model.selectedSessionID,
                                    fontSize: model.terminalFontSize)
                            .opacity(session.id == model.selectedSessionID ? 1 : 0)
                        .allowsHitTesting(session.id == model.selectedSessionID)
                }
                if model.selectedSessionID == nil {
                    placeholder
                }
            }
            }
        }
    }

    private var placeholder: some View {
        VStack(spacing: 8) {
            Image(systemName: "rectangle.connected.to.line.below")
                .font(.system(size: 40)).foregroundStyle(.secondary)
            Text(t("Placeholder.SelectConnection"))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
