// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI

extension Notification.Name {
    static let ghostSocketToggleSessionLog = Notification.Name("ghostSocketToggleSessionLog")
}
import AppKit
import UniformTypeIdentifiers
import MRNGCore

struct PanelTabBar: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                ForEach(model.panels(), id: \.self) { panel in
                    Button { model.selectPanel(panel) } label: {
                        HStack(spacing: 6) {
                            Text(panel)
                                .font(.callout)
                                .fontWeight(panel == model.selectedPanel ? .semibold : .regular)
                            // How many tabs wait behind each name: a dozen panels are a lot
                            // of doors, and the number says which are worth opening.
                            Text("\(model.sessions(inPanel: panel).count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(panel == model.selectedPanel ? Color.accentColor.opacity(0.22) : Color.clear)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
        }
        .background(.bar)
    }
}

/// Measured frame of every tab, in the tab bar's coordinate space. The drag gesture needs
/// them to tell which tab the pointer is over — the same job DockPanelSuite's hit-testing
/// does on Windows.
private struct TabFramesKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

struct SessionTabBar: View {
    @EnvironmentObject var model: AppModel
    @State private var frames: [UUID: CGRect] = [:]

    static let space = "mrnxt.tabbar"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(model.sessions(inPanel: model.selectedPanel)) { session in
                        SessionTabView(session: session, frames: frames)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 4)
                .coordinateSpace(name: Self.space)
                .onPreferenceChange(TabFramesKey.self) { frames = $0 }
                // The reorder must land in one frame, and no ambient animation (the
                // scroll-into-view one below) may adopt it.
                .animation(nil, value: model.sessions.map(\.id))
            }
            // Opening a connection from the sidebar selects its tab, but with enough tabs
            // open that tab can be off-screen — it was selected and invisible until you
            // scrolled the bar by hand. Bring it into view whenever the selection changes.
            .onChange(of: model.selectedSessionID) { _, id in
                guard let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
            .onAppear {
                if let id = model.selectedSessionID { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }
}

/// One tab.
///
/// Reordering is driven by a DragGesture, not by `.onDrag`/`.onDrop`. Those are the system
/// drag-and-drop machinery, and they brought overlapping drop targets that swallowed drops,
/// a snapshot preview drawn over the bar, and no reliable cancel callback. mRemoteNG hits
/// the same problem on Windows and solves it the same way: DockPanelSuite never calls
/// DoDragDrop, it captures the mouse and tracks the moves itself.
struct SessionTabView: View {
    @EnvironmentObject var model: AppModel
    let session: Session
    let frames: [UUID: CGRect]
    @State private var dragX: CGFloat = 0

    private var isDragging: Bool { model.draggingSessionID == session.id }
    private var showsMarker: Bool { model.tabDropTargetID == session.id && !isDragging }

    var body: some View {
        HStack(spacing: 6) {
            NodeIconView(node: session.node).frame(width: 14, height: 14)
            Text(session.title).lineLimit(1)
            Button {
                model.closeSession(session.id)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .frame(width: 16, height: 16)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(session.id == model.selectedSessionID
                    ? Color.accentColor.opacity(0.22) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        // Insertion marker on the edge the tab would land on.
        .overlay(alignment: model.tabDropBefore ? .leading : .trailing) {
            if showsMarker {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.accentColor)
                    .frame(width: 2)
                    .padding(.vertical, 2)
            }
        }
        // Report this tab's frame so the gesture can hit-test against it.
        .background(
            GeometryReader { geo in
                Color.clear.preference(
                    key: TabFramesKey.self,
                    value: [session.id: geo.frame(in: .named(SessionTabBar.space))])
            }
        )
        // The tab follows the pointer. .offset only moves the drawing, so the bar's layout
        // stays put and nothing reflows mid-drag.
        .offset(x: isDragging ? dragX : 0)
        .opacity(isDragging ? 0.75 : 1)
        .zIndex(isDragging ? 1 : 0)
        .modifier(TabHoverPreview(sessionID: session.id, enabled: model.tabHoverPreview))
        .onTapGesture {
            model.hideTabPreview()
            model.selectedSessionID = session.id
        }
        .gesture(
            DragGesture(minimumDistance: 6, coordinateSpace: .named(SessionTabBar.space))
                .onChanged { value in
                    if model.draggingSessionID != session.id { model.draggingSessionID = session.id }
                    dragX = value.translation.width
                    model.updateTabDrop(pointerX: value.location.x, frames: frames,
                                        dragged: session.id)
                }
                .onEnded { _ in
                    dragX = 0
                    model.commitTabDrop()
                }
        )
        .contextMenu {
            Button(t("Context.Reconnect")) { model.reconnect(session) }
            Button(t("Context.NewSession")) { model.newSession(session) }
            Button(t("Context.Disconnect")) { model.closeSession(session.id) }
            if session.kind == .rdp {
                Divider()
                Button(t("Context.SendCtrlAltDel")) { model.sendCtrlAltDel(session) }
                Button(t("Context.ConnectionInfo")) { ConnectionInfoWindow.show(session) }
            }
            Divider()
            Button(t("Context.RevealInSidebar")) { model.revealInSidebar(session.node) }
            Button(t("Context.EditConnection")) {
                // Jump straight to this connection's editor — also selects it
                // in the sidebar so it's clear which one is being edited,
                // instead of hunting for it in the tree.
                model.selectedNodeID = session.node.id
                model.editorVisible = true
            }
            Button(t("Context.RenameTab")) { model.promptAndRename(session) }
            Button(t("Context.DuplicateTab")) { model.duplicate(session) }
            if !session.password.isEmpty {
                Divider()
                Button(t("Context.CopyPassword")) { model.copyPassword(session) }
            }
        }
    }
}

struct SessionView: View {
    @EnvironmentObject var model: AppModel
    let session: Session
    var isActive: Bool = false
    var fontSize: Double = 13

    @State private var isLogging = false
    @State private var includeTimestamps = true
    @State private var maskSecrets = false
    @State private var activeLogURL: URL?
    @State private var logErrorMessage: String?

    @State private var isSearchVisible = false
    @State private var searchQuery = ""
    @State private var caseSensitiveSearch = false
    @State private var searchMatchIndex = 0
    @State private var searchMatchTotal = 0
    @FocusState private var isSearchFieldFocused: Bool

    var body: some View {
        switch session.kind {
        case .ssh, .telnet:
            VStack(spacing: 0) {
                                if isSearchVisible {
                    Divider()
                    terminalSearchBar
                }
                Divider()
                terminalBody
            .onReceive(NotificationCenter.default.publisher(for: .ghostSocketToggleSessionLog)) { _ in
                guard isActive else { return }
                if isLogging { stopLogging() } else { startLogging() }
                model.sessionLogActive = isLogging
                model.sessionLogActiveURL = activeLogURL
            }
            .onChange(of: model.sessionLogIncludeTimestamps) { _, newValue in
                guard isActive else { return }
                includeTimestamps = newValue
                SessionViews.shared.recorder(for: session.id).setIncludeTimestamps(newValue)
            }
            .onChange(of: model.sessionLogMaskSecrets) { _, newValue in
                guard isActive else { return }
                maskSecrets = newValue
                SessionViews.shared.recorder(for: session.id).setMaskSecrets(newValue)
            }
            }
            .onReceive(NotificationCenter.default.publisher(for: .ghostSocketToggleTerminalFind)) { _ in
                guard isActive else { return }
                toggleTerminalSearchBar()
            }
        case .sftp, .externalTool:
            terminalBody
        case .rdp:
            RDPContainer(session: session, isActive: isActive, onDisconnect: {
                model.sessionEnded(session.id)
            })
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var terminalBody: some View {
        if model.isMultiExecActive {
            MultiExecGridView(model: model, fontSize: fontSize)
                .sheet(isPresented: $model.isMultiExecPickerPresented) {
                    MultiExecPickerSheet(model: model)
                }
        } else {
            TerminalContainer(
                session: session,
                isActive: isActive,
                fontSize: fontSize,
                theme: model.terminalTheme,
                cursorBlinkSpeed: model.cursorBlinkSpeed,
                optionAsMetaKey: model.optionAsMetaKey,
                scrollbackLines: model.scrollbackLines,
                onTitleChange: { newTitle in
                    model.updateTitleFromTerminal(session.id, newTitle)
                },
                onEnded: { model.sessionEnded(session.id) }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .sheet(isPresented: $model.isMultiExecPickerPresented) {
                MultiExecPickerSheet(model: model)
            }
        }
    }


    private var terminalSearchBar: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("Find in terminal buffer...", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .focused($isSearchFieldFocused)
                    .onSubmit {
                        runBufferSearch()
                    }

                Button("Find") {
                    runBufferSearch()
                }
                .controlSize(.small)
                .disabled(searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                Toggle("Case Sensitive", isOn: $caseSensitiveSearch)
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                    .onChange(of: caseSensitiveSearch) { _, _ in
                        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            runBufferSearch()
                        }
                    }

                if searchMatchTotal > 0 {
                    Text("\(searchMatchIndex)/\(searchMatchTotal)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)

                    Button {
                        stepMatch(forward: false)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.borderless)
                    .help("Previous match")

                    Button {
                        stepMatch(forward: true)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.borderless)
                    .help("Next match")
                } else if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text("0 matches")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                Button {
                    isSearchVisible = false
                    isSearchFieldFocused = false
                    if let term = SessionViews.shared.view(for: session.id) as? MRNGTerminalView {
                        term.clearBufferSearchHighlights()
                    }
                } label: {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.borderless)
                .help("Close search (Cmd+F)")
            }


        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Color(NSColor.underPageBackgroundColor))
    }

    private func toggleTerminalSearchBar() {
        isSearchVisible.toggle()
        if isSearchVisible {
            DispatchQueue.main.async {
                isSearchFieldFocused = true
            }
        } else {
            isSearchFieldFocused = false
            if let term = SessionViews.shared.view(for: session.id) as? MRNGTerminalView {
                term.clearBufferSearchHighlights()
            }
        }
    }

    private func runBufferSearch() {
        guard let term = SessionViews.shared.view(for: session.id) as? MRNGTerminalView else {
            searchMatchIndex = 0
            searchMatchTotal = 0
            return
        }
        let summary = term.performNativeSearch(
            query: searchQuery,
            caseSensitive: caseSensitiveSearch,
            forward: true
        )
        searchMatchIndex = summary.index
        searchMatchTotal = summary.total
    }

    private func stepMatch(forward: Bool) {
        guard let term = SessionViews.shared.view(for: session.id) as? MRNGTerminalView else { return }
        let summary = term.performNativeSearch(
            query: searchQuery,
            caseSensitive: caseSensitiveSearch,
            forward: forward
        )
        searchMatchIndex = summary.index
        searchMatchTotal = summary.total
    }

    private var sessionLogToolbar: some View {
        HStack(spacing: 10) {
            Image(systemName: isLogging ? "record.circle.fill" : "doc.text")
                .foregroundStyle(isLogging ? .red : .secondary)

            Toggle("Record Session Log", isOn: Binding(
                get: { isLogging },
                set: { wantOn in
                    if wantOn {
                        startLogging()
                    } else {
                        stopLogging()
                    }
                }
            ))
            .toggleStyle(.switch)
            .controlSize(.small)
Toggle("Timestamps", isOn: $includeTimestamps)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .onChange(of: includeTimestamps) { _, newValue in
                    SessionViews.shared.recorder(for: session.id).setIncludeTimestamps(newValue)
                }

            Toggle("Mask Secrets", isOn: $maskSecrets)
                .toggleStyle(.checkbox)
                .controlSize(.small)
                .onChange(of: maskSecrets) { _, newValue in
                    SessionViews.shared.recorder(for: session.id).setMaskSecrets(newValue)
                }

            if let url = activeLogURL {
                Text(url.lastPathComponent)
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Image(systemName: "folder")
                }
                .buttonStyle(.borderless)
                .help("Reveal Log File in Finder")
            }

            if let err = logErrorMessage {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .lineLimit(1)
            }

            Spacer()
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color(NSColor.controlBackgroundColor))
        .onDisappear {
            stopLogging()
        }
    }

    private func startLogging() {
        let panel = NSSavePanel()
        panel.title = "Save Terminal Session Log"
        let safeHost = session.node.hostname.isEmpty ? "session" : session.node.hostname
        panel.nameFieldStringValue = "\(safeHost)-session.log"
        panel.canCreateDirectories = true

        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory())
        let logsDir = appSupport.appendingPathComponent("GhostSocket/Logs", isDirectory: true)
        try? FileManager.default.createDirectory(at: logsDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        panel.directoryURL = logsDir

        guard panel.runModal() == .OK, let targetURL = panel.url else {
            isLogging = false
            return
        }

        do {
            let rec = SessionViews.shared.recorder(for: session.id)
            try rec.prepare(to: targetURL, includeTimestamps: includeTimestamps, maskSecrets: maskSecrets)
            if let term = SessionViews.shared.view(for: session.id) as? MRNGTerminalView {
                term.beginSessionRecording(recorder: rec)
            }
            activeLogURL = targetURL
            logErrorMessage = nil
            isLogging = true
        } catch {
            isLogging = false
            activeLogURL = nil
            logErrorMessage = error.localizedDescription
        }
    }

    private func stopLogging() {
        if let term = SessionViews.shared.view(for: session.id) as? MRNGTerminalView {
            term.endSessionRecording(synchronous: false)
        } else {
            SessionViews.shared.recorder(for: session.id).cancel()
        }
        isLogging = false
    }
}

struct TabHoverPreview: ViewModifier {
    static let space = "mrngWindow"
    @EnvironmentObject var model: AppModel
    let sessionID: UUID
    let enabled: Bool

    func body(content: Content) -> some View {
        if enabled {
            content.background(
                GeometryReader { geo in
                    Color.clear
                        .contentShape(Rectangle())
                        .onHover { inside in
                            model.hoverTab(sessionID, inside: inside,
                                           anchor: geo.frame(in: .named(Self.space)))
                        }
                }
            )
        } else {
            content
        }
    }
}
