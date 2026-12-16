// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import Combine
import UniformTypeIdentifiers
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

/// On-disk record of the open sessions for a given file, so they can be
/// reopened on next launch. Stores only node IDs + panel — never passwords
/// (those are re-derived from the confCons file on restore).
private struct SavedSessionState: Codable {
    struct Item: Codable { let nodeID: String; let sftp: Bool; let panel: String }
    let file: String
    let items: [Item]
    let selectedNodeID: String?
    let selectedSftp: Bool
    let selectedPanel: String?
}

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
    @Published var selectedSessionID: UUID? {
        didSet {
            // Whatever changed the tab — a click, a shortcut, a closed tab — the preview of
            // another one has no business staying up.
            if tabPreview != nil { hideTabPreview() }
            // Each panel remembers the tab it was left on, so coming back to it lands
            // there and not on whichever tab happens to be first.
            if let id = selectedSessionID, let s = sessions.first(where: { $0.id == id }) {
                lastSelectedByPanel[s.panel] = id
            }
            schedulePersistSessionState()
        }
    }
    private var lastSelectedByPanel: [String: UUID] = [:]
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
        guard let dragged = draggingSessionID, let target = tabDropTargetID, dragged != target,
              let from = sessions.firstIndex(where: { $0.id == dragged }),
              let targetIdx = sessions.firstIndex(where: { $0.id == target }),
              sessions[from].panel == sessions[targetIdx].panel else { return }
        let moved = sessions.remove(at: from)
        guard var insert = sessions.firstIndex(where: { $0.id == target }) else {
            sessions.insert(moved, at: min(from, sessions.count))
            return
        }
        if !tabDropBefore { insert += 1 }
        sessions.insert(moved, at: insert)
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
    private let prefs = Preferences.shared
    private var prefsRelay: AnyCancellable?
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
            guard let cred = VaultStore.shared.credentials.first(where: { $0.id == id }) else {
                return nil
            }
            return (username: cred.username, domain: cred.domain, password: cred.password)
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

    deinit { autosaveTimer?.invalidate() }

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
        let iterations = 1000
        guard let protectedEnc = MRNGCrypto.encrypt(
            plaintext: "ThisIsNotProtected",
            password: MRNGCrypto.defaultPassword,
            iterations: iterations) else {
            return String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
        }
        let blank = ConfCons(
            encryptionEngine: "AES",
            blockCipherMode: "GCM",
            kdfIterations: iterations,
            fullFileEncryption: false,
            protected: protectedEnc,
            confVersion: "2.6",
            roots: []
        )
        do {
            guard let xml = ConfConsSerializer.serialize(blank) else {
                return String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
            }
            try xml.write(to: url, atomically: true, encoding: String.Encoding.utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return nil
        } catch {
            return String(format: t("Error.SaveFailed"), error.localizedDescription)
        }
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

    /// Validates the container hierarchy using `GhostSocketFolderGraphValidator` to reject
    /// duplicate folder IDs, missing parents, self-parents, or parent cycles.
    private func validateFolderGraph(roots: [MRNGNode]) throws {
        var containers: [MRNGNode] = []
        var visited = Set<ObjectIdentifier>()
        var stack = roots.reversed().map { $0 }
        while let current = stack.popLast() {
            let oid = ObjectIdentifier(current)
            guard visited.insert(oid).inserted else { continue }
            if current.isContainer {
                containers.append(current)
            }
            for child in current.children.reversed() {
                stack.append(child)
            }
        }
        guard !containers.isEmpty else { return }

        var idMap: [String: UUID] = [:]
        func uuid(for rawId: String) -> UUID {
            if let existing = idMap[rawId] { return existing }
            let mapped = UUID(uuidString: rawId) ?? UUID()
            idMap[rawId] = mapped
            return mapped
        }

        let folderNodes = containers.map { folder in
            let folderUUID = uuid(for: folder.id)
            let parentUUID: UUID?
            if let parent = folder.parent, parent.isContainer {
                parentUUID = uuid(for: parent.id)
            } else {
                parentUUID = nil
            }
            return GhostSocketFolderNode(
                id: folderUUID,
                parentId: parentUUID,
                name: folder.name
            )
        }
        try GhostSocketFolderGraphValidator.validate(folderNodes)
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
        let vaultID = node.credentialID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vaultID.isEmpty {
            return node.resolvedVaultCredential?.password ?? ""
        }
        return decrypt(node.encryptedPassword)
    }

    func decryptedGatewayPassword(for node: MRNGNode) -> String {
        let vaultID = node.credentialID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vaultID.isEmpty {
            return node.resolvedVaultCredential?.password ?? ""
        }
        return decrypt(node.gatewayEncryptedPassword)
    }

    func decryptedOOBPassword(for node: MRNGNode) -> String {
        let vaultID = node.oobCredentialID.trimmingCharacters(in: .whitespacesAndNewlines)
        if !vaultID.isEmpty {
            return node.resolvedOOBVaultCredential?.password ?? ""
        }
        return decrypt(node.oobEncryptedPassword)
    }

    /// A stored secret in plain text; empty when there is none or it doesn't decrypt.
    func decrypt(_ enc: String) -> String {
        guard !enc.isEmpty, let doc else { return "" }
        return MRNGCrypto.decrypt(base64: enc, password: masterPassword, iterations: doc.kdfIterations) ?? ""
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
        guard let doc, !plaintext.isEmpty else { return nil }
        return MRNGCrypto.encrypt(plaintext: plaintext, password: masterPassword, iterations: doc.kdfIterations)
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
    private func targetContainer() -> MRNGNode? {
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

    private func duplicateName(for node: MRNGNode) -> String {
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

    private func insertNew(_ node: MRNGNode) {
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

    private func descendants(of node: MRNGNode) -> [MRNGNode] {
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
        guard let xml = ConfConsSerializer.serialize(doc, password: masterPassword) else {
            loadError = String(format: t("Error.SaveFailed"), t("Error.EncryptionFailed"))
            return
        }
        backUp(url)
        do {
            try xml.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            dirty = false
        } catch {
            loadError = String(format: t("Error.SaveFailed"), error.localizedDescription)
        }
    }

    /// Copy the file aside before overwriting it, then drop the oldest copies beyond the
    /// configured count. Same shape as mRemoteNG (FileBackupCreator + FileBackupPruner):
    /// one copy per save, newest N kept, count 0 turns the feature off.
    ///
    /// One deliberate difference: a count of 0 only stops NEW copies, it does not delete
    /// the ones already there. mRemoteNG's pruner would remove all of them, and quietly
    /// throwing away every backup because a setting was toggled is not a trade worth making.
    private func backUp(_ url: URL) {
        BackupManager.backUp(url, keepCount: prefs.backupKeepCount)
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

    /// Tabs whose connection has stopped — closed by the server, failed to connect, or the
    /// ssh process gone. Kept so opening the connection again revives its tab in place.
    private var endedSessions = Set<UUID>()

    func sessionEnded(_ id: UUID) {
        endedSessions.insert(id)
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
        if let dead = sessions.first(where: { $0.node === node && $0.kind == wanted && endedSessions.contains($0.id) }) {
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
    private func open(_ session: Session, nameInTitle: Session.NameInTitle?) {
        var session = session
        session.nameInTitle = nameInTitle
        sessions.append(session)
        selectedSessionID = session.id
        selectedPanel = session.panel
    }

    /// Distinct panels (in first-seen order) among the currently open sessions.
    func panels() -> [String] {
        var seen = Set<String>(); var out: [String] = []
        for s in sessions where !seen.contains(s.panel) { seen.insert(s.panel); out.append(s.panel) }
        return out
    }

    func sessions(inPanel panel: String?) -> [Session] {
        sessions.filter { $0.panel == panel }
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
        let ordered = panels().flatMap { sessions(inPanel: $0) }
        guard !ordered.isEmpty else { return }
        let current = ordered.firstIndex { $0.id == selectedSessionID } ?? (delta > 0 ? -1 : 0)
        let next = ordered[((current + delta) % ordered.count + ordered.count) % ordered.count]
        selectedPanel = next.panel
        selectedSessionID = next.id
    }

    func selectPanel(_ panel: String) {
        selectedPanel = panel
        let inPanel = sessions.filter { $0.panel == panel }
        // The tab this panel was left on, if it is still open there; the first one otherwise.
        if let remembered = lastSelectedByPanel[panel], inPanel.contains(where: { $0.id == remembered }) {
            selectedSessionID = remembered
        } else if let first = inPanel.first {
            selectedSessionID = first.id
        }
    }

    func closeSession(_ id: UUID) {
        endedSessions.remove(id)
        sessions.removeAll { $0.id == id }
        if selectedSessionID == id {
            // Prefer a session in the current panel; otherwise the last session.
            let inPanel = sessions.last { $0.panel == selectedPanel }
            let next = inPanel ?? sessions.last
            selectedSessionID = next?.id
            selectedPanel = next?.panel
        }
    }

    /// Reconnect: replace the session with a new one (fresh id) -> the view is
    /// recreated and the underlying process restarts.
    func reconnect(_ session: Session) {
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
        endedSessions.remove(session.id)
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
    private static func sessionsKey(for path: String) -> String { "openSessions:" + path }

    /// Persist the currently open connections for the loaded file. Only node IDs
    /// + panel are written (never passwords); external-tool tabs are excluded.
    private func persistSessionState() {
        guard restoreSessions, let file = fileURL?.path else {
            if let file = fileURL?.path {
                UserDefaults.standard.removeObject(forKey: AppModel.sessionsKey(for: file))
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
            UserDefaults.standard.set(data, forKey: AppModel.sessionsKey(for: file))
        }
    }

    /// Reopen the connections saved from the previous launch, if the setting is
    /// on and the saved state belongs to the file that just loaded. Nodes that
    /// no longer exist in the file are skipped.
    private func restoreOpenSessions() {
        guard restoreSessions, let file = fileURL?.path else { return }
        var blob = UserDefaults.standard.data(forKey: AppModel.sessionsKey(for: file))
        if blob == nil {
            // Written by versions before the key was split per file; consume it once.
            if let legacy = UserDefaults.standard.data(forKey: "openSessions"),
               let state = try? JSONDecoder().decode(SavedSessionState.self, from: legacy),
               state.file == file {
                blob = legacy
                UserDefaults.standard.removeObject(forKey: "openSessions")
            }
        }
        guard let data = blob,
              let state = try? JSONDecoder().decode(SavedSessionState.self, from: data),
              state.file == file else { return }
        for item in state.items {
            guard let node = node(byID: item.nodeID), !node.isContainer else { continue }
            if item.sftp { openSFTP(node) } else { connect(node) }
        }
        if let sn = state.selectedNodeID,
           let match = sessions.first(where: { $0.node.id == sn && ($0.kind == .sftp) == state.selectedSftp }) {
            selectedSessionID = match.id
        }
        if let p = state.selectedPanel { selectedPanel = p }
    }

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

    // MARK: - Tree (expansion / visibility)

    /// Visible rows (DFS). When search is active -> filter (matching connections + their parent folders).
    func visibleRows() -> [FlatRow] {
        guard let doc else { return [] }
        let q = searchText.trimmingCharacters(in: .whitespaces).lowercased()

        if q.isEmpty {
            var out: [FlatRow] = []
            func walk(_ node: MRNGNode, depth: Int) {
                out.append(FlatRow(node: node, depth: depth))
                if node.isContainer && expandedIDs.contains(node.id) {
                    for child in node.children { walk(child, depth: depth + 1) }
                }
            }
            for root in doc.roots { walk(root, depth: 0) }
            return out
        }

        // Filtering: include matching nodes + their ancestors (context).
        // Search also matches Panel. If a FOLDER matches, include its whole subtree.
        func matches(_ n: MRNGNode) -> Bool {
            n.name.lowercased().contains(q)
                || n.hostname.lowercased().contains(q)
                || n.protocolType.lowercased().contains(q)
                || n.descr.lowercased().contains(q)
                || n.panel.lowercased().contains(q)
        }
        var keep = Set<String>()
        @discardableResult
        func mark(_ n: MRNGNode, ancestorMatched: Bool) -> Bool {
            let effectiveMatch = matches(n) || ancestorMatched
            var childMatch = false
            for c in n.children where mark(c, ancestorMatched: effectiveMatch) { childMatch = true }
            if effectiveMatch || childMatch {
                keep.insert(n.id)
                return true
            }
            return false
        }
        doc.roots.forEach { mark($0, ancestorMatched: false) }

        var out: [FlatRow] = []
        func emit(_ n: MRNGNode, depth: Int) {
            guard keep.contains(n.id) else { return }
            out.append(FlatRow(node: n, depth: depth))
            for c in n.children { emit(c, depth: depth + 1) }
        }
        doc.roots.forEach { emit($0, depth: 0) }
        return out
    }

    func toggleExpanded(_ id: String) {
        if expandedIDs.contains(id) { expandedIDs.remove(id) } else { expandedIDs.insert(id) }
    }

    func expandAll() {
        guard let doc else { return }
        expandedIDs = Set(doc.allNodes().filter { $0.isContainer }.map { $0.id })
    }

    func collapseAll() {
        expandedIDs = []
    }

    private func expandedKey() -> String? {
        fileURL.map { "expanded:" + $0.path }
    }

    private func saveExpanded() {
        guard let key = expandedKey() else { return }
        UserDefaults.standard.set(Array(expandedIDs), forKey: key)
    }

    /// Load saved state; if none, fall back to the Expanded attribute from the XML.
    private func loadExpanded(for doc: ConfCons) {
        if let key = expandedKey(), let saved = UserDefaults.standard.array(forKey: key) as? [String] {
            expandedIDs = Set(saved)
        } else {
            expandedIDs = Set(doc.allNodes()
                .filter { $0.isContainer && $0.attributes["Expanded"] == "true" }
                .map { $0.id })
        }
    }
}
