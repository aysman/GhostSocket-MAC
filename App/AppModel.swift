// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
import MRNGCore

/// Everything about one open configuration file: the tree, the sessions on its tabs, and
/// the passphrase they are stored under. There is one per window — the AppKit-side pieces
/// that need a model without an @EnvironmentObject find it through WindowRegistry.
@MainActor
final class AppModel: ObservableObject {
    @Published var doc: ConfCons?
    @Published var pendingVaultUnlockNode: MRNGNode? = nil
    @Published var passwordManagerVisible: Bool = false
    @Published var loadError: String?
    @Published var fileURL: URL?
    @Published var selectedNodeID: String?
    @Published var searchText: String = ""
    private var sessionPersistWork: DispatchWorkItem?

    private func schedulePersistSessionState() {
        sessionPersistWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.persistSessionState()
        }
        sessionPersistWork = work
        DispatchQueue.main.async(execute: work)
    }

    @Published var sessions: [Session] = [] {
        didSet { schedulePersistSessionState() }
    }
    let sessionManager = SessionManager()

    @Published var selectedSessionID: UUID? {
        didSet {
            if tabPreview != nil { hideTabPreview() }
            sessionManager.recordSelectedSession(selectedSessionID, in: sessions)
            schedulePersistSessionState()
        }
    }
    @Published var isMultiExecActive = false
    @Published var isMultiExecPickerPresented = false
    @Published var multiExecBroadcastEnabled = false
    @Published var multiExecSessionIDs: [UUID] = []
    @Published var multiExecLayoutRaw: String = "grid2x2"
    @Published var sessionLogActive: Bool = false
    @Published var sessionLogIncludeTimestamps: Bool = true
    @Published var sessionLogMaskSecrets: Bool = true
    @Published var sessionLogActiveURL: URL? = nil

    @Published var selectedPanel: String? {
        didSet { schedulePersistSessionState() }
    }
    @Published var expandedIDs: Set<String> = [] {
        didSet { saveExpanded() }
    }
    @Published var dirty = false
    @Published var treeVersion = 0
    /// Node id the sidebar should scroll to; consumed (reset to nil) by the list.
    @Published var scrollTarget: String?
    @Published var pendingDelete: MRNGNode?
    /// Tab being dragged in the session bar, the tab it is over, and which side of it.
    /// Driven by a DragGesture rather than the system drag-and-drop: mRemoteNG does the
    /// same on Windows (DockPanelSuite captures the mouse and filters WM_MOUSEMOVE /
    /// WM_LBUTTONUP; it never calls DoDragDrop). Tracking the mouse directly avoids the
    /// overlapping drop targets and the missing cancel callback that come with the OS
    /// drag machinery.
    @Published var draggingSessionID: UUID?
    @Published var tabDropTargetID: UUID?
    @Published var tabDropBefore: Bool = true
    @Published var dropIndicator: DropIndicator?
    private var dropClearWork: DispatchWorkItem?

    /// Sets the indicator and schedules auto-clear (~0.35s after the drag stops).
    func setDropIndicator(_ ind: DropIndicator) {
        if dropIndicator != ind { dropIndicator = ind }
        dropClearWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.dropIndicator = nil }
        dropClearWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: w)
    }

    func clearDropIndicator() {
        dropClearWork?.cancel()
        dropIndicator = nil
    }

    /// Work out which tab the pointer is over and which side of it, from the measured tab
    /// frames. Only publishes when the answer actually changes, so a drag produces a few
    /// updates rather than one per mouse move.
    func updateTabDrop(pointerX: CGFloat, frames: [UUID: CGRect], dragged: UUID) {
        var target: UUID?
        var before = true
        for (id, frame) in frames where id != dragged {
            if pointerX >= frame.minX, pointerX <= frame.maxX {
                target = id
                before = pointerX < frame.midX
                break
            }
        }
        if tabDropTargetID != target { tabDropTargetID = target }
        if tabDropBefore != before { tabDropBefore = before }
    }

    /// Apply the pending reorder. Not animated: animating a ForEach reorder of
    /// different-width items makes SwiftUI cross-fade the removal against the insertion at
    /// one position, drawing both tabs on top of each other instead of sliding them.
    func commitTabDrop() {
        defer {
            draggingSessionID = nil
            tabDropTargetID = nil
        }
        sessionManager.reorderTabs(
            draggedID: draggingSessionID,
            targetID: tabDropTargetID,
            before: tabDropBefore,
            sessions: &sessions
        )
    }
    /// Deliberately NOT persisted: it is the visibility of a modal, not a preference.
    /// It used to be saved and restored, but selectedNodeID isn't, so quitting with the
    /// editor open reopened it on an empty selection — a blank sheet with no buttons and
    /// no way out.
    @Published var editorVisible: Bool = false
    /// The panel switcher and the tab strip, hidden to give the session their room.
    @Published var tabBarsHidden = false
    /// Bound to the split view, so full screen can put the sidebar away and bring it back.
    @Published var sidebarVisibility: NavigationSplitViewVisibility = .automatic
    /// What full screen put away, to restore on the way out. nil = not in full screen.
    private var beforeFullScreen: (sidebar: NavigationSplitViewVisibility, tabBarsHidden: Bool)?

    // MARK: - Application preferences

    /// These belong to the app, not to the file, so they live in a single shared object
    /// (see Preferences). They are forwarded here because every view already reaches them
    /// through the model, and because a per-window copy would have let two windows disagree
    /// about the font size. The relay below republishes the shared object's changes as our
    /// own, so all windows redraw together.
    let prefs = Preferences.shared
    var prefsRelay: AnyCancellable?
    private var vaultCancellables = Set<AnyCancellable>()

    var uiFontSize: Double {
        get { prefs.uiFontSize } set { prefs.uiFontSize = newValue }
    }
    var terminalFontSize: Double {
        get { prefs.terminalFontSize } set { prefs.terminalFontSize = newValue }
    }
    var terminalTheme: String {
        get { prefs.terminalTheme } set { prefs.terminalTheme = newValue }
    }
    var scrollbackLines: Int {
        get { prefs.scrollbackLines } set { prefs.scrollbackLines = newValue }
    }
    var rowHeight: Double {
        get { prefs.rowHeight } set { prefs.rowHeight = newValue }
    }
    var showProtocol: Bool {
        get { prefs.showProtocol } set { prefs.showProtocol = newValue }
    }
    var showPasswordPlain: Bool {
        get { prefs.showPasswordPlain } set { prefs.showPasswordPlain = newValue }
    }
    var cursorBlinkSpeed: CursorBlinkSpeed {
        get { prefs.cursorBlinkSpeed } set { prefs.cursorBlinkSpeed = newValue }
    }
    var optionAsMetaKey: Bool {
        get { prefs.optionAsMetaKey } set { prefs.optionAsMetaKey = newValue }
    }
    var updateTabTitleFromTerminal: Bool {
        get { prefs.updateTabTitleFromTerminal } set { prefs.updateTabTitleFromTerminal = newValue }
    }
    var closeTabOnDisconnect: Bool {
        get { prefs.closeTabOnDisconnect } set { prefs.closeTabOnDisconnect = newValue }
    }
    var tabHoverPreview: Bool { prefs.tabHoverPreview }

    /// The tab whose live preview is showing, and where the tab sits in the window.
    struct TabPreview: Equatable {
        let id: UUID
        let anchor: CGRect
    }
    @Published private(set) var tabPreview: TabPreview?
    private var tabPreviewWork: DispatchWorkItem?

    /// The pointer entered or left a tab. The preview follows after a short rest, only for a
    /// tab that is not the one on screen, and never mid-drag.
    func hoverTab(_ id: UUID, inside: Bool, anchor: CGRect) {
        tabPreviewWork?.cancel()
        guard inside else {
            if tabPreview?.id == id { tabPreview = nil }
            return
        }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.tabHoverPreview, id != self.selectedSessionID,
                  self.draggingSessionID == nil else { return }
            self.tabPreview = TabPreview(id: id, anchor: anchor)
        }
        tabPreviewWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    func hideTabPreview() {
        tabPreviewWork?.cancel()
        if tabPreview != nil { tabPreview = nil }
    }
    var restoreSessions: Bool {
        get { prefs.restoreSessions } set { prefs.restoreSessions = newValue }
    }
    var autosaveMinutes: Int {
        get { prefs.autosaveMinutes } set { prefs.autosaveMinutes = newValue }
    }
    var backupKeepCount: Int {
        get { prefs.backupKeepCount } set { prefs.backupKeepCount = newValue }
    }
    var sharedFolderPath: String {
        get { prefs.sharedFolderPath } set { prefs.sharedFolderPath = newValue }
    }
    var diagnosticLogging: Bool {
        get { prefs.diagnosticLogging } set { prefs.diagnosticLogging = newValue }
    }
    var externalTools: [ExternalTool] {
        get { prefs.externalTools } set { prefs.externalTools = newValue }
    }

    /// Passphrase the file's stored passwords are encrypted with. Starts as mRemoteNG's
    /// default and is replaced once the user unlocks a file that uses a custom one.
    @Published private(set) var masterPassword = MRNGCrypto.defaultPassword
    /// True when the open file uses a passphrase other than mRemoteNG's public default.
    var hasCustomMasterPassword: Bool { masterPassword != MRNGCrypto.defaultPassword }
    /// Set while a file is open but still locked, so the UI can ask for the passphrase.
    @Published var needsMasterPassword: URL?

    init() {
        _ = VaultStore.shared
        MRNGNode.credentialResolver = { id in
            if Thread.isMainThread {
                return MainActor.assumeIsolated {
                    guard let cred = VaultStore.shared.credentials.first(where: { $0.id == id }) else {
                        return nil
                    }
                    return (username: cred.username, domain: cred.domain, password: cred.password)
                }
            }
            return DispatchQueue.main.sync {
                guard let cred = VaultStore.shared.credentials.first(where: { $0.id == id }) else {
                    return nil
                }
                return (username: cred.username, domain: cred.domain, password: cred.password)
            }
        }
        VaultStore.shared.$credentials
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.treeVersion &+= 1
            }
            .store(in: &vaultCancellables)
        VaultStore.shared.$isLocked
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.treeVersion &+= 1
            }
            .store(in: &vaultCancellables)
        // Take the snapshot of what was open at quit before any window rewrites the list.
        _ = LaunchState.openDocuments
        prefsRelay = prefs.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            // The interval may be what just changed; rescheduling is a no-op if it isn't.
            DispatchQueue.main.async { self?.rescheduleAutosave() }
        }
        WindowRegistry.shared.register(self)
        rescheduleAutosave()
    }

    deinit { MainActor.assumeIsolated { autosaveTimer?.invalidate() } }

    // MARK: - Autosave

    private var autosaveTimer: Timer?
    private var autosaveTimerMinutes = 0
    private func rescheduleAutosave() {
        let minutes = prefs.autosaveMinutes
        guard minutes != autosaveTimerMinutes else { return }
        autosaveTimerMinutes = minutes
        autosaveTimer?.invalidate()
        autosaveTimer = nil
        guard minutes > 0 else { return }
        let t = Timer(timeInterval: TimeInterval(minutes) * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.autosave() }
        }
        // .common so it keeps firing while a menu is open or a window is being dragged.
        RunLoop.main.add(t, forMode: .common)
        autosaveTimer = t
    }

    private func autosave() {
        guard prefs.autosaveMinutes > 0, dirty, doc != nil, fileURL != nil else { return }
        // Never write out a file that is still locked: its passwords are encrypted with a
        // passphrase we haven't been given, and nothing here should touch it unattended.
        guard needsMasterPassword == nil else { return }
        save()
    }

    private var started = false

    /// Load whatever this window is meant to show. `request` is a specific file, a
    /// deliberately blank window, or — when nil, which is the window macOS opens at launch —
    /// whatever was open last time. Called from the window's onAppear, which can fire more
    /// than once, so it only ever runs its first time.
    func start(request: WindowRequest?) {
        guard !started else { return }
        started = true

        let path: String?
        if let request {
            path = request.path.isEmpty ? nil : request.path
        } else {
            path = LaunchState.openDocuments.first ?? UserDefaults.standard.string(forKey: "lastOpenedFile")
        }
        guard let path, FileManager.default.fileExists(atPath: path) else { return }
        let url = URL(fileURLWithPath: path)
        // Another window may already have it: two windows on one file would be two
        // independent copies of the tree, and the last save would win. This is the restore
        // path racing with whatever macOS reopened by itself, so the spare window goes away
        // rather than sitting there empty.
        if let existing = WindowRegistry.shared.model(withFile: url), existing !== self {
            DispatchQueue.main.async { WindowRegistry.shared.window(for: self)?.close() }
            return
        }
        load(url: url)
        if needsMasterPassword == nil && !VaultStore.shared.isLocked {
            restoreOpenSessions()
        }
    }

    func zoomTerminal(_ delta: Double) {
        terminalFontSize = min(28, max(8, terminalFontSize + delta))
    }

    /// Import a Royal TS / Royal TSX document into the open configuration. The imported
    /// tree is appended at the root; nothing is written to disk until the file is saved,
    /// so a bad import can be abandoned by closing without saving.
    func importRoyalTSPanel() {
        guard doc != nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = []
        panel.allowsOtherFileTypes = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.message = t("Import.RoyalPrompt")
        guard panel.runModal() == .OK, let url = panel.url else { return }

        do {
            let result = try RoyalTSImporter.load(fileURL: url)
            try validateFolderGraph(roots: result.roots)
            guard var d = doc else { return }
            for root in result.roots {
                root.parent = nil
                d.roots.append(root)
                expandedIDs.insert(root.id)
            }
            doc = d
            markDirty()

            let alert = NSAlert()
            alert.messageText = t("Import.DoneTitle")
            var body = String(format: t("Import.DoneBody"), result.connections, result.documentName)
            if result.passwordsNotImported > 0 {
                body += "\n\n" + String(format: t("Import.NoPasswordNote"), result.passwordsNotImported)
            }
            if !result.skipped.isEmpty {
                let list = result.skipped.sorted { $0.key < $1.key }
                    .map { "\($0.key) × \($0.value)" }.joined(separator: ", ")
                body += "\n\n" + String(format: t("Import.SkippedNote"), list)
            }
            alert.informativeText = body
            alert.runModal()
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = t("Import.FailedTitle")
            alert.informativeText = error.localizedDescription
            alert.runModal()
        }
    }

    /// Import Microsoft .rdp files, as many as are picked, into the selected folder (the
    /// folder of the selected connection, or the top of the tree). Like the Royal TS import,
    /// nothing is written until the file is saved.
    func importRDPFilesPanel() {
        guard doc != nil else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "rdp") ?? .data]
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = t("Import.RDPPrompt")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }

        let parent = targetContainer()
        var imported: [MRNGNode] = []
        var failed: [String] = []
        var hadPasswords = false
        let urls = panel.urls.sorted {
            $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
        }
        for url in urls {
            guard let data = try? Data(contentsOf: url) else {
                failed.append(String(format: t("Import.RDPUnreadable"), url.lastPathComponent))
                continue
            }
            let settings = RDPFile.parse(data: data)
            guard let node = RDPFile.makeConnection(name: url.deletingPathExtension().lastPathComponent,
                                                    settings: settings) else {
                failed.append(String(format: t("Import.RDPNoAddress"), url.lastPathComponent))
                continue
            }
            hadPasswords = hadPasswords || RDPFile.hadPassword(settings)
            imported.append(node)
        }
        for node in imported {
            if let parent { parent.addChild(node) } else { doc?.roots.append(node) }
        }
        if !imported.isEmpty {
            if let parent { expandedIDs.insert(parent.id) }
            if let last = imported.last { revealInSidebar(last) }
            markDirty()
        }

        let alert = NSAlert()
        alert.alertStyle = imported.isEmpty ? .warning : .informational
        alert.messageText = t("Import.RDPDoneTitle")
        var body = parent.map { String(format: t("Import.RDPDoneBodyFolder"), imported.count, urls.count, $0.name) }
            ?? String(format: t("Import.RDPDoneBodyRoot"), imported.count, urls.count)
        if hadPasswords { body += "\n\n" + t("Import.RDPPasswordNote") }
        if !failed.isEmpty { body += "\n\n" + t("Import.RDPFailedNote") + "\n" + failed.joined(separator: "\n") }
        alert.informativeText = body
        alert.runModal()
    }

	// MARK: - mRemoteNG XML Export

    func exportMRemoteXMLPanel() {
        guard let sourceDoc = doc else { return }
        guard let options = promptMRemoteNGExportOptions() else { return }

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.xml]
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        let baseName = fileURL?.deletingPathExtension().lastPathComponent ?? "confCons"
        panel.nameFieldStringValue = "\(baseName)-mRemoteNG.xml"
        panel.message = "Export hosts and folders to mRemoteNG XML"

        guard panel.runModal() == .OK, let targetURL = panel.url else { return }

        let exportDoc = MRemoteNGExporter.makeExportDocument(from: sourceDoc, options: options)
        guard let xml = ConfConsSerializer.serialize(exportDoc, password: masterPassword) else {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
            alert.runModal()
            return
        }

        do {
            try xml.write(to: targetURL, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: targetURL.path)
        } catch {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(format: t("Error.SaveFailed"), error.localizedDescription)
            alert.runModal()
        }
    }

    private func promptMRemoteNGExportOptions() -> MRemoteNGExportOptions? {
        let choices: [(MRemoteNGExportCredentialsOption, String)] = [
            (.keep, "Keep username and password"),
            (.excludeUsername, "Exclude username"),
            (.excludePassword, "Exclude password"),
            (.excludeUsernameAndPassword, "Exclude username and password")
        ]

        let alert = NSAlert()
        alert.messageText = "Export mRemoteNG XML"
        alert.informativeText = "Export all folders and connections without modifying the open document."
        alert.addButton(withTitle: "Export…")
        alert.addButton(withTitle: t("Delete.Cancel"))

        let label = NSTextField(labelWithString: "Credentials:")
        label.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        label.textColor = .secondaryLabelColor

        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 300, height: 26), pullsDown: false)
        for (_, title) in choices {
            popup.addItem(withTitle: title)
        }
        popup.selectItem(at: 0)

        let compatCheckbox = NSButton(
            checkboxWithTitle: "Preserve mRemoteNG compatibility",
            target: nil,
            action: nil
        )
        compatCheckbox.state = .on

        let stack = NSStackView(views: [label, popup, compatCheckbox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 8
        stack.frame = NSRect(x: 0, y: 0, width: 320, height: 78)

        alert.accessoryView = stack
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let idx = max(0, min(popup.indexOfSelectedItem, choices.count - 1))
        return MRemoteNGExportOptions(
            credentialsOption: choices[idx].0,
            mRemoteNGCompatible: compatCheckbox.state == .on
        )
    }

    func openFilePanel() {
        WindowRouter.shared.openFilePanel(preferring: self)
    }

    /// Create a new, empty confCons.xml at a user-chosen location and open it.
    func newDocumentPanel() {
        WindowRouter.shared.newDocumentPanel(preferring: self)
    }

    /// Build an empty ConfCons (mRemoteNG 2.6, default passphrase) and write it to disk.
    /// Returns nil on success, or a message describing why it failed.
    static func writeEmptyDocument(to url: URL) -> String? {
        DocumentStore.writeEmptyDocument(to: url)
    }

    /// Close the current document and return to the empty state.
    /// Disconnects all sessions; the next launch will not auto-reopen anything.
    func closeDocument() {
        let closing = fileURL
        // Stop all open sessions (RDP threads, terminal subprocesses, etc.).
        for s in sessions { closeSession(s.id) }
        sessions.removeAll()
        selectedSessionID = nil
        selectedPanel = nil
        doc = nil
        fileURL = nil
        loadError = nil
        selectedNodeID = nil
        searchText = ""
        expandedIDs.removeAll()
        editorVisible = false
        pendingDelete = nil
        dirty = false
        if UserDefaults.standard.string(forKey: "lastOpenedFile") == closing?.path {
            UserDefaults.standard.removeObject(forKey: "lastOpenedFile")
        }
        WindowRegistry.shared.syncOpenDocuments()
    }

    /// A file encrypted as a whole whose password is not known yet: there is no tree to show
    /// until it is unlocked, only what is needed to check a candidate password.
    private var lockedFile: (url: URL, protected: String, iterations: Int)?

    func load(url: URL, password: String? = nil) {
        do {
            let parsed: ConfCons
            do {
                parsed = try ConfConsParser.parse(fileURL: url, password: password ?? MRNGCrypto.defaultPassword)
            } catch ConfConsError.passwordRequired(let protected, let iterations) {
                // The whole file is under a master password of its own: the one remembered
                // for it, if it fits, otherwise ask — the tree itself is behind it this time.
                if password == nil, let saved = rememberedMasterPassword(for: url),
                   MRNGCrypto.passwordIsCorrect(protectedBase64: protected, password: saved, iterations: iterations) {
                    load(url: url, password: saved)
                    return
                }
                self.doc = nil
                self.fileURL = url
                self.lockedFile = (url, protected, iterations)
                self.loadError = t("Error.FileLocked")
                self.needsMasterPassword = url
                return
            }
            try validateFolderGraph(roots: parsed.roots)
            self.lockedFile = nil
            self.fileURL = url
            self.doc = parsed
            self.loadError = nil
            // Ids rewritten on load have to reach the disk, or the next launch repairs the
            // same file again with different ids and nothing remembered about those nodes
            // (open sessions, jump hosts) survives a restart.
            if parsed.repairedDuplicateIDs > 0 { markDirty() }
            UserDefaults.standard.set(url.path, forKey: "lastOpenedFile")
            WindowRegistry.shared.syncOpenDocuments()
            loadExpanded(for: parsed)
            // Work out the passphrase: the public default, one already in the keychain for
            // this file, or ask. An empty Protected attribute means nothing to check against.
            self.masterPassword = password ?? MRNGCrypto.defaultPassword
            self.needsMasterPassword = nil
            if password == nil, !parsed.protected.isEmpty,
               !MRNGCrypto.passwordIsCorrect(protectedBase64: parsed.protected,
                                             password: MRNGCrypto.defaultPassword,
                                             iterations: parsed.kdfIterations) {
                if let saved = rememberedMasterPassword(for: url),
                   MRNGCrypto.passwordIsCorrect(protectedBase64: parsed.protected,
                                                password: saved,
                                                iterations: parsed.kdfIterations) {
                    self.masterPassword = saved
                } else {
                    self.needsMasterPassword = url
                }
            }
        } catch {
            self.doc = nil
            self.loadError = String(format: t("Error.ParseFailed"), "\(error)")
        }
    }

    func node(byID id: String?) -> MRNGNode? {
        guard let id, let doc else { return nil }
        return doc.allNodes().first { $0.id == id }
    }

    private func validateFolderGraph(roots: [MRNGNode]) throws {
        try DocumentStore.validateFolderGraph(roots: roots)
    }

    /// The jump hosts standing between this Mac and `node`, resolved to what ssh needs.
    ///
    /// Lives here rather than in the terminal view because it takes both halves the view
    /// does not have: the document, to look an id up, and the master password, to read
    /// each hop's own saved password.
    func hops(for node: MRNGNode) -> [Session.Hop] {
        ConnectionHopResolver.hops(
            for: node,
            resolveNode: { self.node(byID: $0) },
            decryptPassword: { self.decryptedPassword(for: $0) }
        )
    }

    func decryptedPassword(for node: MRNGNode) -> String {
        DocumentStore.decryptedPassword(for: node, doc: doc, masterPassword: masterPassword)
    }

    func decryptedGatewayPassword(for node: MRNGNode) -> String {
        DocumentStore.decryptedGatewayPassword(for: node, doc: doc, masterPassword: masterPassword)
    }

    func decryptedOOBPassword(for node: MRNGNode) -> String {
        DocumentStore.decryptedOOBPassword(for: node, doc: doc, masterPassword: masterPassword)
    }

    /// A stored secret in plain text; empty when there is none or it doesn't decrypt.
    func decrypt(_ enc: String) -> String {
        DocumentStore.decrypt(enc, doc: doc, masterPassword: masterPassword)
    }

    private func rememberedMasterPassword(for url: URL) -> String? {
        do {
            return try MasterPasswordStore.password(for: url)
        } catch {
            reportMasterPasswordFailure(error.localizedDescription)
            return nil
        }
    }

    /// Try to unlock the open file with `candidate`. Returns false if it doesn't decrypt
    /// the Protected blob, leaving the file locked.
    @discardableResult
    func unlock(with candidate: String, remember: Bool) -> Bool {
        if doc == nil, let locked = lockedFile {
            guard MRNGCrypto.passwordIsCorrect(protectedBase64: locked.protected, password: candidate,
                                               iterations: locked.iterations) else { return false }
            if remember {
                do {
                    try MasterPasswordStore.save(candidate, for: locked.url)
                } catch {
                    reportMasterPasswordFailure(error.localizedDescription)
                    return false
                }
            }
            load(url: locked.url, password: candidate)
            guard doc != nil else { return false }
            restoreOpenSessions()
            return true
        }
        guard let doc, !doc.protected.isEmpty else { return false }
        guard MRNGCrypto.passwordIsCorrect(protectedBase64: doc.protected,
                                           password: candidate,
                                           iterations: doc.kdfIterations) else { return false }
        if remember, let url = fileURL {
            do {
                try MasterPasswordStore.save(candidate, for: url)
            } catch {
                reportMasterPasswordFailure(error.localizedDescription)
                return false
            }
        }
        masterPassword = candidate
        needsMasterPassword = nil
        treeVersion &+= 1
        return true
    }

    /// Change the file's master password: every stored password is decrypted with the old
    /// passphrase and re-encrypted with the new one, and the root Protected blob is rebuilt
    /// with the marker mRemoteNG expects. Nothing is written to disk until the file is
    /// saved, so a mistake can still be abandoned by closing without saving.
    ///
    /// Passing mRemoteNG's default passphrase removes the protection.
    ///
    /// All or nothing. It used to skip nodes that would not decrypt with the old passphrase
    /// and carry on, which left those passwords sealed under a key the file no longer
    /// admitted to using — unrecoverable after the next save, and silent about it. Now the
    /// whole document is converted in memory first, and a single failure abandons the change
    /// with the file untouched.
    ///
    /// Returns true when the passphrase was changed.
    @discardableResult
    func changeMasterPassword(to newPassword: String) -> Bool {
        guard var doc else { return false }
        let old = masterPassword
        guard old != newPassword else { return false }

        let secretKeys = ["Password", "RDGatewayPassword", "NXTOOBPassword", "VNCProxyPassword"]
        var converted: [(node: MRNGNode, updates: [String: String])] = []
        var unreadable = 0
        for node in doc.allNodes() {
            var updates: [String: String] = [:]
            var nodeFailed = false
            for attrKey in secretKeys {
                let encVal = node.attributes[attrKey] ?? ""
                guard !encVal.isEmpty else { continue }
                guard let plain = MRNGCrypto.decrypt(base64: encVal, password: old,
                                                     iterations: doc.kdfIterations) else {
                    unreadable += 1
                    nodeFailed = true
                    break
                }
                guard let sealed = MRNGCrypto.encrypt(plaintext: plain, password: newPassword,
                                                      iterations: doc.kdfIterations) else {
                    reportMasterPasswordFailure(t("Master.FailedEncrypt"))
                    return false
                }
                updates[attrKey] = sealed
            }
            if !nodeFailed && !updates.isEmpty {
                converted.append((node, updates))
            }
        }
        guard unreadable == 0 else {
            reportMasterPasswordFailure(String(format: t("Master.FailedUnreadable"), unreadable))
            return false
        }
        guard let protectedBlob = MRNGCrypto.makeProtected(password: newPassword,
                                                           iterations: doc.kdfIterations) else {
            reportMasterPasswordFailure(t("Master.FailedEncrypt"))
            return false
        }

        if let url = fileURL {
            do {
                if newPassword == MRNGCrypto.defaultPassword {
                    try MasterPasswordStore.clear(for: url)
                } else {
                    try MasterPasswordStore.save(newPassword, for: url)
                }
            } catch {
                reportMasterPasswordFailure(error.localizedDescription)
                return false
            }
        }

        for item in converted {
            for (k, v) in item.updates {
                item.node.attributes[k] = v
            }
        }
        doc.protected = protectedBlob
        self.doc = doc
        masterPassword = newPassword
        markDirty()
        return true
    }

    private func reportMasterPasswordFailure(_ body: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("Master.FailedTitle")
        alert.informativeText = body
        alert.runModal()
    }

    /// Nil when there is nothing to encrypt or the encryption failed — never an empty
    /// string, which a caller would happily write over a perfectly good password.
    func encrypt(_ plaintext: String) -> String? {
        DocumentStore.encrypt(plaintext, doc: doc, masterPassword: masterPassword)
    }

    // MARK: - Editing / saving

    func markDirty() { dirty = true; treeVersion &+= 1; retitleRenamedConnections() }

    /// A tab named after its connection follows a rename as you type, as the sidebar row does.
    private func retitleRenamedConnections() {
        for i in sessions.indices {
            guard let around = sessions[i].nameInTitle else { continue }
            let title = around.prefix + sessions[i].node.name + around.suffix
            if sessions[i].title != title { sessions[i].title = title }
        }
    }

    /// Reveal a node in the sidebar: expand every ancestor so the row exists, select it,
    /// and ask the list to scroll to it. The search filter is cleared first — an active
    /// filter can exclude the target from visibleRows(), and then the jump would silently
    /// do nothing.
    func revealInSidebar(_ node: MRNGNode) {
        if !searchText.isEmpty { searchText = "" }
        var ancestor = node.parent
        while let cur = ancestor {
            expandedIDs.insert(cur.id)
            ancestor = cur.parent
        }
        selectedNodeID = node.id
        scrollTarget = node.id
    }

    /// Container into which new nodes are inserted, derived from the current selection.
    func targetContainer() -> MRNGNode? {
        if let sel = node(byID: selectedNodeID) {
            return sel.isContainer ? sel : sel.parent
        }
        return nil
    }

    func addConnection(protocolType: String = "RDP") {
        let baseName = protocolType == "RDP"
            ? t("Connection.NewConnectionName")
            : "New \(protocolType) Connection"
        let node = MRNGNode.makeConnection(name: baseName, protocolType: protocolType)
        insertNew(node)
    }

    func addFolder() {
        let node = MRNGNode.makeContainer(name: t("Connection.NewFolderName"))
        insertNew(node)
    }

    func duplicateNode(_ node: MRNGNode) {
        let copied = node.deepCopy(name: duplicateName(for: node))
        if let parent = node.parent {
            let idx = parent.children.firstIndex { $0 === node } ?? parent.children.count - 1
            parent.addChild(copied, at: idx + 1)
            expandedIDs.insert(parent.id)
        } else {
            let idx = doc?.roots.firstIndex { $0 === node } ?? ((doc?.roots.count ?? 1) - 1)
            doc?.roots.insert(copied, at: min(idx + 1, doc?.roots.count ?? 0))
            copied.parent = nil
        }
        if copied.isContainer {
            expandedIDs.insert(copied.id)
        }
        selectedNodeID = copied.id
        markDirty()
    }

// MARK: - Full screen

    /// Full screen is for the session: the sidebar and the tab bars go, and come back as
    /// they were on the way out. Either can still be brought back while in full screen.
    func willEnterFullScreen() {
        guard beforeFullScreen == nil else { return }
        beforeFullScreen = (sidebarVisibility, tabBarsHidden)
        sidebarVisibility = .detailOnly
        tabBarsHidden = true
    }

    func willExitFullScreen() {
        guard let saved = beforeFullScreen else { return }
        beforeFullScreen = nil
        sidebarVisibility = saved.sidebar
        tabBarsHidden = saved.tabBarsHidden
    }

    /// The next or previous tab, in the order the tab bars show them, panels included —
    /// the way across when the bars are hidden.
    func selectAdjacentSession(_ delta: Int) {
        guard let next = sessionManager.adjacentSession(delta: delta, currentID: selectedSessionID, in: sessions) else { return }
        selectedPanel = next.panel
        selectedSessionID = next.id
    }

    func selectPanel(_ panel: String) {
        selectedPanel = panel
        if let targetID = sessionManager.preferredSessionID(forPanel: panel, in: sessions) {
            selectedSessionID = targetID
        }
    }

    func closeSession(_ id: UUID) {
        TerminalHostCache.shared.remove(for: id)
        multiExecSessionIDs.removeAll { $0 == id }
        sessionManager.closeSession(
            id,
            sessions: &sessions,
            selectedSessionID: &selectedSessionID,
            selectedPanel: &selectedPanel
        )
    }

    /// Reconnect in-place for terminal sessions to preserve scrollback history.
    /// Falls back to a fresh session for non-terminal session kinds (e.g. RDP).
    func reconnect(_ session: Session) {
        guard let idx = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        guard session.kind == .ssh || session.kind == .sftp || session.kind == .telnet else {
            newSession(session)
            return
        }
        // Build a refreshed Session copy (fields are immutable `let` constants) without
        // replacing sessions[idx], so the tab keeps its original id and scrollback buffer.
        var refreshed = Session(
            title: session.title,
            kind: session.kind,
            node: session.node,
            password: session.temporary ? session.password : decryptedPassword(for: session.node),
            panel: session.panel,
            command: session.command,
            gatewayPassword: session.temporary ? session.gatewayPassword
                                               : decryptedGatewayPassword(for: session.node),
            temporary: session.temporary,
            hops: hops(for: session.node),
            oobEnabled: session.temporary ? session.oobEnabled : session.node.oobEnabled,
            oobUsername: session.temporary ? session.oobUsername : session.node.oobUsername,
            oobPassword: session.temporary ? session.oobPassword : decryptedOOBPassword(for: session.node)
        )
        refreshed.nameInTitle = session.nameInTitle
        sessionManager.clearEnded(session.id)
        selectedSessionID = session.id
        selectedPanel = session.panel
        NotificationCenter.default.post(
            name: .ghostSocketReconnectTerminal,
            object: session.id,
            userInfo: ["session": refreshed]
        )
    }

    /// Start a brand-new session (fresh id) -> recreates the view and clears scrollback history.
    func newSession(_ session: Session) {
        guard let idx = sessions.firstIndex(where: { $0.id == session.id }) else { return }
        // Re-read the password from the node instead of reusing the one captured when the
        // tab was first opened. Editing the credentials of a failed session and hitting
        // Reconnect otherwise retried with the stale password — the only way to pick up the
        // change was closing the tab and opening it again from the sidebar. Everything else
        // (host, user, domain) is already read live from the node at connect time.
        // A temporary session has nothing stored to re-read: it keeps what it was given.
        var fresh = Session(title: session.title, kind: session.kind, node: session.node,
                            password: session.temporary ? session.password : decryptedPassword(for: session.node),
                            panel: session.panel,
                            command: session.command,
                            gatewayPassword: session.temporary ? session.gatewayPassword
                                                               : decryptedGatewayPassword(for: session.node),
                            temporary: session.temporary,
                            hops: hops(for: session.node),
                            oobEnabled: session.temporary ? session.oobEnabled : session.node.oobEnabled,
                            oobUsername: session.temporary ? session.oobUsername : session.node.oobUsername,
                            oobPassword: session.temporary ? session.oobPassword : decryptedOOBPassword(for: session.node))
        fresh.nameInTitle = session.nameInTitle
        sessionManager.clearEnded(session.id)
        sessions[idx] = fresh
        selectedSessionID = fresh.id
        selectedPanel = fresh.panel
    }

    func duplicate(_ session: Session) {
        if session.temporary {
            connectTemporary(session.node, password: session.password)
        } else {
            connect(session.node)
        }
    }

    /// A connection that is not part of the configuration (see RDPLaunch).
    func connectTemporary(_ node: MRNGNode, password: String) {
        let session = Session(title: node.name, kind: .rdp, node: node, password: password,
                              panel: node.panel.isEmpty ? "General" : node.panel,
                              temporary: true)
        open(session, nameInTitle: .plain)
    }

    // MARK: - Session restore (remember open connections across launches)

    /// Key under which one file's open connections are remembered. Keyed by path because
    /// several files can be open at once, one window each — a single shared key meant the
    /// last window to touch a tab overwrote every other window's list.
    private static func sessionsKey(for path: String) -> String {
        SessionManager.sessionsKey(for: path)
    }

    /// Persist the currently open connections for the loaded file. Only node IDs
    /// + panel are written (never passwords); external-tool tabs are excluded.
    private func persistSessionState() {
        sessionManager.persist(
            sessions: sessions,
            selectedSessionID: selectedSessionID,
            selectedPanel: selectedPanel,
            filePath: fileURL?.path,
            enabled: restoreSessions
        )
    }

    /// Reopen the connections saved from the previous launch, if the setting is
    /// on and the saved state belongs to the file that just loaded. Nodes that
    /// no longer exist in the file are skipped.
    private func restoreOpenSessions() {
        guard restoreSessions,
              let file = fileURL?.path,
              needsMasterPassword == nil,
              let state = sessionManager.loadSavedState(for: file) else { return }
        for item in state.items {
            guard let node = node(byID: item.nodeID), !node.isContainer else { continue }
            if nodeRequiresUnlockedVault(node) { continue }
            if item.sftp { openSFTP(node) } else { connect(node) }
        }
        if let sn = state.selectedNodeID,
           let match = sessions.first(where: { $0.node.id == sn && ($0.kind == .sftp) == state.selectedSftp }) {
            selectedSessionID = match.id
        }
        if let p = state.selectedPanel { selectedPanel = p }
    }
}
