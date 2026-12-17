// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import Sparkle

@main
struct MRemoteApp: App {
    @StateObject private var lang = LanguageManager.shared
    @NSApplicationDelegateAdaptor(QuitGuardDelegate.self) private var appDelegate

    // Sparkle auto-updater. Held for the app's lifetime (no AppDelegate in a
    // SwiftUI app). startingUpdater: true starts it now and schedules the
    // automatic background checks (interval from SUScheduledCheckInterval).
    private let updaterController: SPUStandardUpdaterController

    init() {
        MRemoteApp.raiseFileDescriptorLimit()
        updaterController = SPUStandardUpdaterController(
            startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        // Faster tooltips (macOS default is around 2 seconds).
        UserDefaults.standard.register(defaults: ["NSInitialToolTipDelay": 500])
        // SwiftUI's Settings scene refuses manual resize; we use a Window(id:)
        // for preferences instead. Disable automatic window tabbing so the
        // preferences window can't be merged into a tab group (must be in init,
        // applicationDidFinishLaunching is too late).
        NSWindow.allowsAutomaticWindowTabbing = false
        // Load OpenSSL's legacy provider so NTLM (MD4) works for RDP against
        // non-AD Windows hosts — otherwise NLA fails with a misleading
        // "transport failed". Must run before the first connection.
        GhostSocketSessionTerminationMessages.defaultTranslator = { t($0) }
        RDPClient.initCrypto()
        // Files copied in a remote session become pasteable in the Finder through a File
        // Provider domain; it has to be registered before the first copy arrives.
        RemoteClipboardServer.shared.start()
    }

    /// macOS hands a GUI app a soft limit of 256 open file descriptors, and an RDP session
    /// is expensive in them: every WinPR event, message queue and channel is a pipe, so
    /// seven of them plus a few terminals sit right on the ceiling. The session that crosses
    /// it fails deep inside the connect — "MessageQueue_New failed!", then
    /// ERRCONNECT_POST_CONNECT_FAILED — which reads like a server problem and is not one.
    /// Measured on a real tree: highest descriptor in use 255, limit 256, the seventh RDP
    /// tab dead. The hard limit is kern.maxfilesperproc (92160 here), so there is room.
    private static func raiseFileDescriptorLimit() {
        var lim = rlimit()
        guard getrlimit(RLIMIT_NOFILE, &lim) == 0 else { return }
        let wanted: rlim_t = 8192
        guard lim.rlim_cur < wanted else { return }
        lim.rlim_cur = min(wanted, lim.rlim_max)
        setrlimit(RLIMIT_NOFILE, &lim)
    }

    var body: some Scene {
        // One window per configuration file, each with its own AppModel: separate trees,
        // separate tabs, separate master password — so two files can be open side by side,
        // or on two monitors. The WindowRequest says which file a window opens.
        WindowGroup(for: WindowRequest.self) { $request in
            DocumentWindow(request: request)
                .environmentObject(lang)
                .frame(minWidth: 900, minHeight: 560)
        }
        // An .rdp file or rdp:// link goes to a window that is already open rather than
        // conjuring up a new one; only with none open does SwiftUI make one.
        .handlesExternalEvents(matching: ["*"])
        .commands {
            MRNGCommands(updater: updaterController.updater, language: lang.choice)
        }

        // A real Window (not the Settings scene) so it can be resized manually.
        Window(t("Settings.Title"), id: "preferences") {
            SettingsView()
                .environmentObject(lang)
                .background(PreferencesWindowConfigurator())
        }
        .windowResizability(.contentMinSize)
    }
}

/// One document window. Owns the model; SwiftUI creates a fresh one per window.
struct DocumentWindow: View {
    let request: WindowRequest?
    @StateObject private var model = AppModel()
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ContentView()
            .environmentObject(model)
            .background(WindowChrome(fileURL: model.fileURL, model: model))
            // Publishes this window's model to the menu bar while it is frontmost.
            .focusedSceneValue(\.appModel, model)
            // Observed, unlike the value above: menu titles that follow the model's state.
            .focusedSceneObject(model)
            .handlesExternalEvents(preferring: ["*"], allowing: ["*"])
            .onOpenURL { url in RDPLaunch.open([url], preferring: model) }
            .onAppear {
                // Opening a window is a view-only action; hand it to the router so the menu
                // bar and the launch-time restore can open windows too.
                WindowRouter.shared.openWindowAction = openWindow
                model.start(request: request)
                WindowRouter.shared.restoreWindowsOnce()
            }
    }
}

/// The menu bar. Built once for the whole app, so it acts on whichever window is frontmost
/// (`@FocusedValue`) rather than on a model of its own.
struct MRNGCommands: Commands {
    let updater: SPUUpdater
    /// Not read: taking the current language as a value is what makes SwiftUI rebuild the
    /// menu titles when it changes.
    let language: LanguageManager.Choice

    @FocusedValue(\.appModel) private var model: AppModel?
    @FocusedObject private var observedModel: AppModel?

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button(t("Menu.About")) { AboutPanel.show() }
            Divider()
            CheckForUpdatesView(updater: updater)
        }
        CommandGroup(replacing: .appSettings) {
            Button(t("Settings.Title")) { openPreferences() }
                .keyboardShortcut(",", modifiers: .command)
            Divider()
            Button("Menedżer haseł…") { model?.passwordManagerVisible = true }
                .keyboardShortcut("p", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .help) {
            Button(t("Menu.HelpWindow")) { HelpWindow.show() }
            Button(t("Menu.WhatsNew")) { WhatsNewWindow.show() }
            Divider()
            Button(t("Menu.ViewOnGitHub")) {
                open("https://github.com/aysman/GhostSocket-MAC")
            }
            Button(t("Menu.ReportIssue")) {
                open("https://github.com/aysman/GhostSocket-MAC/issues/new")
            }
            Button(t("Menu.EmailAuthor")) {
                open("mailto:aysman@interia.pl")
            }
        }
        CommandGroup(replacing: .newItem) {
            Button(t("Menu.NewWindow")) { WindowRouter.shared.newWindow() }
                .keyboardShortcut("n")
            Button(t("Menu.NewFile")) { WindowRouter.shared.newDocumentPanel(preferring: model) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button(t("Menu.OpenFile")) { WindowRouter.shared.openFilePanel(preferring: model) }
                .keyboardShortcut("o")
            Divider()
            Button(t("Menu.ImportRoyalTS")) { model?.importRoyalTSPanel() }
                .disabled(model?.doc == nil)
			Button("Export mRemoteNG XML…") { model?.exportMRemoteXMLPanel() }
                .disabled(model?.doc == nil)
            Button(t("Menu.ImportRDP")) { model?.importRDPFilesPanel() }
                .disabled(model?.doc == nil)
            Divider()
            // Cmd+W closes a tab, as in Safari — it used to close the window and take every
            // open connection down with it, one key away from Cmd+Q.
            Button(t("Menu.CloseTab")) { closeTab() }
                .keyboardShortcut("w")
            Button(t("Menu.CloseWindow")) { closeWindow() }
                .keyboardShortcut("w", modifiers: [.command, .shift])
            Button(t("Menu.CloseFile")) { model?.closeDocument() }
                .disabled(model?.doc == nil)
        }
        CommandGroup(after: .saveItem) {
            Button(t("Menu.Save")) { model?.save() }
                .keyboardShortcut("s")

            Divider()

            Button("Find in Terminal...") {
                NotificationCenter.default.post(name: .ghostSocketToggleTerminalFind, object: nil)
            }
            .keyboardShortcut("f", modifiers: .command)
                .disabled(model?.dirty != true)
        }
        CommandGroup(after: .toolbar) {
            Button(t("Menu.ZoomIn")) { model?.zoomTerminal(+1) }
                .keyboardShortcut("=", modifiers: .command)
            Button(t("Menu.ZoomOut")) { model?.zoomTerminal(-1) }
                .keyboardShortcut("-", modifiers: .command)
            Divider()
            // ⌥⌘ rather than ⇧⌘: in an RDP session Command stands in for Ctrl, and these
            // menu shortcuts are taken before the session sees them — ⇧⌘T would be the
            // remote browser's Ctrl+Shift+T.
            Button(observedModel?.tabBarsHidden == true ? t("Menu.ShowTabBars") : t("Menu.HideTabBars")) {
                observedModel?.tabBarsHidden.toggle()
            }
            .keyboardShortcut("t", modifiers: [.command, .option])
            .disabled(observedModel == nil)
            // Not ⌃Tab: Windows applications use Ctrl+Tab themselves.
            Button(t("Menu.NextTab")) { model?.selectAdjacentSession(+1) }
                .keyboardShortcut("]", modifiers: [.command, .shift])
                .disabled(observedModel?.sessions.isEmpty != false)
            Button(t("Menu.PreviousTab")) { model?.selectAdjacentSession(-1) }
                .keyboardShortcut("[", modifiers: [.command, .shift])
                .disabled(observedModel?.sessions.isEmpty != false)
        }
    }

    /// Close the selected tab; with none open (or in an auxiliary window such as Settings)
    /// fall back to closing the window, which runs the same confirmation the red button does.
    private func closeTab() {
        if let model, let id = model.selectedSessionID {
            model.closeSession(id)
            return
        }
        closeWindow()
    }

    private func closeWindow() {
        NSApp.keyWindow?.performClose(nil)
    }

    private func openPreferences() {
        WindowRouter.shared.openWindowAction?(id: "preferences")
    }

    private func open(_ urlString: String) {
        if let u = URL(string: urlString) { NSWorkspace.shared.open(u) }
    }
}

private struct PreferencesWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        scheduleConfigure(view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        scheduleConfigure(nsView)
    }

    private func scheduleConfigure(_ view: NSView) {
        DispatchQueue.main.async {
            guard let window = view.window else { return }
            window.styleMask.insert(.resizable)
            let minSize = NSSize(width: 500, height: 460)
            window.minSize = minSize
            window.contentMinSize = minSize
            let unlimited = NSSize(
                width: CGFloat.greatestFiniteMagnitude,
                height: CGFloat.greatestFiniteMagnitude
            )
            window.maxSize = unlimited
            window.contentMaxSize = unlimited
            window.standardWindowButton(.zoomButton)?.isEnabled = true
        }
    }
}

struct SettingsView: View {
    // Observe so all tab labels re-evaluate t(...) on language change.
    @EnvironmentObject var lang: LanguageManager
    var body: some View {
        TabView {
            AppearanceSettings()
                .tabItem { Label(t("Settings.Appearance"), systemImage: "paintbrush") }
            ToolsSettings()
                .tabItem { Label(t("Settings.Tools"), systemImage: "wrench.and.screwdriver") }
            SecuritySettings()
                .tabItem { Label(t("Settings.Security"), systemImage: "lock.shield") }
            LanguageSettings()
                .tabItem { Label(t("Settings.Language"), systemImage: "globe") }
        }
        // Min + ideal only (no max) so the preferences Window can be dragged
        // freely larger; .windowResizability(.contentMinSize) on the scene keeps
        // the min. The grouped Forms scroll inside each tab.
        .frame(minWidth: 500, idealWidth: 560, minHeight: 460, idealHeight: 620)
        .id(lang.choice) // force SwiftUI to rebuild tab item labels on switch
    }
}

struct AppearanceSettings: View {
    /// Preferences apply to the whole app; the master password belongs to one file, so that
    /// row follows the frontmost document window.
    @ObservedObject private var prefs = Preferences.shared
    @ObservedObject private var registry = WindowRegistry.shared
    @State private var changingMaster = false

    var body: some View {
        Form {
            Section(t("Settings.Appearance")) {
                VStack(alignment: .leading) {
                    Text(String(format: t("Settings.UIFontSize"), Int(prefs.uiFontSize)))
                    Slider(value: $prefs.uiFontSize, in: 10...22, step: 1)
                }
                VStack(alignment: .leading) {
                    Text(String(format: t("Settings.TerminalFontSize"), Int(prefs.terminalFontSize)))
                    Slider(value: $prefs.terminalFontSize, in: 8...28, step: 1)
                }
                Picker(t("Settings.TerminalTheme"), selection: $prefs.terminalTheme) {
                    ForEach(TerminalThemes.names, id: \.self) { Text($0).tag($0) }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.NetworkSyntaxHighlighting"), isOn: $prefs.networkSyntaxHighlighting)
                    Text(t("Settings.NetworkSyntaxHighlightingNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Picker(t("Settings.CursorBlink"), selection: $prefs.cursorBlinkSpeed) {
                    ForEach(CursorBlinkSpeed.allCases) { s in
                        Text(s.label).tag(s)
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker(t("Settings.Scrollback"), selection: $prefs.scrollbackLines) {
                        Text(String(format: t("Settings.ScrollbackLines"), "1.000")).tag(1000)
                        Text(String(format: t("Settings.ScrollbackLines"), "5.000")).tag(5000)
                        Text(String(format: t("Settings.ScrollbackLines"), "10.000")).tag(10000)
                        Text(String(format: t("Settings.ScrollbackLines"), "25.000")).tag(25000)
                        Text(String(format: t("Settings.ScrollbackLines"), "50.000")).tag(50000)
                        Text(String(format: t("Settings.ScrollbackLines"), "100.000")).tag(100000)
                        Text(String(format: t("Settings.ScrollbackLines"), "250.000")).tag(250000)
                        Text(String(format: t("Settings.ScrollbackLines"), "500.000")).tag(500000)
                        Text(String(format: t("Settings.ScrollbackLines"), "750.000")).tag(750000)
                        Text(String(format: t("Settings.ScrollbackLines"), "1.000.000")).tag(1000000)
                    }
                    Text(t("Settings.ScrollbackNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle(t("Settings.UpdateTabTitleFromTerminal"), isOn: $prefs.updateTabTitleFromTerminal)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.ScancodeTyping"), isOn: $prefs.rdpScancodeTyping)
                    Text(t("Settings.ScancodeTypingNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.OptionSendsAlt"), isOn: $prefs.rdpOptionSendsAlt)
                    Text(t("Settings.OptionSendsAltNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker(t("Settings.CommandAsCtrl"), selection: $prefs.rdpCommandAsCtrl) {
                        Text(t("Settings.CommandAsCtrl.Both")).tag(CommandAsCtrl.both)
                        Text(t("Settings.CommandAsCtrl.Left")).tag(CommandAsCtrl.left)
                        Text(t("Settings.CommandAsCtrl.Right")).tag(CommandAsCtrl.right)
                    }
                    Text(t("Settings.CommandAsCtrlNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.OptimizeForRetina"), isOn: $prefs.rdpOptimizeForRetina)
                    Text(t("Settings.OptimizeForRetinaNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker(t("Settings.Interpolation"), selection: $prefs.rdpInterpolation) {
                        Text(t("Settings.Interpolation.Automatic")).tag("automatic")
                        Text(t("Settings.Interpolation.Smooth")).tag("smooth")
                        Text(t("Settings.Interpolation.Sharp")).tag("sharp")
                    }
                    Text(t("Settings.InterpolationNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.CommandWClosesTab"), isOn: $prefs.commandWClosesTab)
                    Text(t("Settings.CommandWClosesTabNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker(t("Settings.FullScreenMenuBar"), selection: $prefs.fullScreenMenuBar) {
                        Text(t("Settings.FullScreenMenuBar.System")).tag(FullScreenMenuBarMode.system)
                        Text(t("Settings.FullScreenMenuBar.Delayed")).tag(FullScreenMenuBarMode.delayed)
                        Text(t("Settings.FullScreenMenuBar.Immersive")).tag(FullScreenMenuBarMode.immersive)
                    }
                    Text(t("Settings.FullScreenMenuBarNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.OptionAsMeta"), isOn: $prefs.optionAsMetaKey)
                    Text(t("Settings.OptionAsMetaNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading) {
                    Text(String(format: t("Settings.RowHeight"), Int(prefs.rowHeight)))
                    Slider(value: $prefs.rowHeight, in: 16...44, step: 1)
                }
                Toggle(t("Settings.ShowProtocol"), isOn: $prefs.showProtocol)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.TabHoverPreview"), isOn: $prefs.tabHoverPreview)
                    Text(t("Settings.TabHoverPreviewNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle(t("Settings.CloseTabOnDisconnect"), isOn: $prefs.closeTabOnDisconnect)
                Toggle(t("Settings.RestoreSessions"), isOn: $prefs.restoreSessions)
                VStack(alignment: .leading, spacing: 4) {
                    Picker(t("Settings.Autosave"), selection: $prefs.autosaveMinutes) {
                        Text(t("Settings.AutosaveOff")).tag(0)
                        ForEach([1, 2, 5, 10, 15, 30], id: \.self) { m in
                            Text(String(format: t("Settings.AutosaveMinutes"), m)).tag(m)
                        }
                    }
                    Text(t("Settings.AutosaveNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Picker(t("Settings.BackupKeep"), selection: $prefs.backupKeepCount) {
                        Text(t("Settings.BackupKeepOff")).tag(0)
                        ForEach([5, 10, 20, 50, 100], id: \.self) { n in
                            Text(String(format: t("Settings.BackupKeepCount"), n)).tag(n)
                        }
                    }
                    Text(t("Settings.BackupKeepNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.RestoreWindows"), isOn: $prefs.restoreWindows)
                    Text(t("Settings.RestoreWindowsNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.ShowWhatsNew"), isOn: $prefs.showWhatsNewAfterUpdate)
                    Text(t("Settings.ShowWhatsNewNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Toggle(t("Settings.ShowPasswordPlain"), isOn: $prefs.showPasswordPlain)
                masterPasswordRow
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(t("Settings.SharedFolder"))
                            .fixedSize()
                        Spacer(minLength: 8)
                        Text(prefs.sharedFolderPath.isEmpty
                             ? t("Settings.SharedFolderNone")
                             : (prefs.sharedFolderPath as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.head)
                            .frame(minWidth: 80, alignment: .trailing)
                        Button(t("Settings.SharedFolderChoose")) {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = false
                            panel.canChooseDirectories = true
                            panel.allowsMultipleSelection = false
                            panel.prompt = t("Settings.SharedFolderChoose")
                            if panel.runModal() == .OK, let url = panel.url {
                                prefs.sharedFolderPath = url.path
                            }
                        }
                        .fixedSize()
                        if !prefs.sharedFolderPath.isEmpty {
                            Button(t("Settings.SharedFolderClear")) { prefs.sharedFolderPath = "" }
                                .fixedSize()
                        }
                    }
                    Text(t("Settings.SharedFolderNote"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(t("Settings.DiagnosticLogging"), isOn: $prefs.diagnosticLogging)
                    if prefs.diagnosticLogging {
                        HStack(alignment: .top, spacing: 8) {
                            Text(t("Settings.DiagnosticLoggingNote"))
                                .font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button(t("Settings.RevealLog")) {
                                NSWorkspace.shared.selectFile(
                                    nil, inFileViewerRootedAtPath: Preferences.logDirectory.path)
                            }
                            .font(.caption)
                            .fixedSize()
                        }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    /// The master password is a property of one configuration file, so it names the file it
    /// will change — with several windows open, "the master password" is ambiguous.
    @ViewBuilder private var masterPasswordRow: some View {
        if let model = registry.frontModel {
            MasterPasswordSettingsRow(model: model, changingMaster: $changingMaster)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(t("Settings.MasterPassword"))
                        .fixedSize()
                    Spacer(minLength: 8)
                    Text(t("Settings.MasterPasswordDefault"))
                        .foregroundStyle(Color.red)
                        .lineLimit(1)
                    Button(t("Settings.MasterPasswordChange")) {}
                        .disabled(true)
                        .fixedSize()
                }
                Text(t("Settings.MasterPasswordNote"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct MasterPasswordSettingsRow: View {
    @ObservedObject var model: AppModel
    @Binding var changingMaster: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(t("Settings.MasterPassword"))
                    .fixedSize()
                Spacer(minLength: 8)
                Text(model.hasCustomMasterPassword
                     ? t("Settings.MasterPasswordCustom")
                     : t("Settings.MasterPasswordDefault"))
                    .foregroundStyle(model.hasCustomMasterPassword ? Color.secondary : Color.red)
                    .lineLimit(1)
                Button(t("Settings.MasterPasswordChange")) {
                    guard model.doc != nil else { return }
                    changingMaster = true
                }
                .disabled(model.doc == nil)
                .fixedSize()
            }
            if let name = model.fileURL?.lastPathComponent {
                Text(String(format: t("Settings.MasterPasswordFor"), name))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Text(t("Settings.MasterPasswordNote"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .sheet(isPresented: $changingMaster) {
            ChangeMasterPasswordSheet(isPresented: $changingMaster)
                .environmentObject(model)
        }
    }
}

struct ToolsSettings: View {
    @ObservedObject private var prefs = Preferences.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(t("Settings.ToolsMacros"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            List {
                ForEach($prefs.externalTools) { $tool in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            TextField(t("Settings.ToolNamePlaceholder"), text: $tool.name)
                                .frame(minWidth: 120, maxWidth: .infinity)
                            Button(role: .destructive) {
                                prefs.externalTools.removeAll { $0.id == tool.id }
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                            .fixedSize()
                        }
                        TextField(t("Settings.ToolCommandPlaceholder"), text: $tool.commandLine)
                            .font(.system(.callout, design: .monospaced))
                            .frame(minWidth: 120, maxWidth: .infinity)
                    }
                    .padding(.vertical, 2)
                }
            }
            .frame(minHeight: 160)
            Button {
                prefs.externalTools.append(ExternalTool(name: "New tool", commandLine: ""))
            } label: {
                Label(t("Settings.ToolAdd"), systemImage: "plus")
            }
            .fixedSize()
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

struct LanguageSettings: View {
    @EnvironmentObject var lang: LanguageManager
    var body: some View {
        Form {
            Section(t("Settings.Language")) {
                Picker(t("Settings.LanguagePicker"), selection: $lang.choice) {
                    ForEach(LanguageManager.Choice.allCases) { c in
                        Text(c.displayName).tag(c)
                    }
                }
                .pickerStyle(.menu)
                Text(t("Settings.LanguageNote"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .formStyle(.grouped)
    }
}


private struct KnownHostEntry: Identifiable {
    let id: Int
    let rawLine: String
    let hostSummary: String
    let keySummary: String

    init(index: Int, line: String) {
        self.id = index
        self.rawLine = line
        let parts = line.split(whereSeparator: { $0.isWhitespace })
        if parts.count >= 3 {
            self.hostSummary = String(parts[0])
            let keyType = String(parts[1])
            let keyBody = String(parts[2])
            let tail = keyBody.count > 14 ? "...\(keyBody.suffix(10))" : keyBody
            self.keySummary = "\(keyType) \(tail)"
        } else {
            self.hostSummary = line
            self.keySummary = ""
        }
    }
}

struct SecuritySettings: View {
    @State private var httpCerts: [(endpoint: String, fingerprint: String)] = []
    @State private var rdpCerts: [(endpoint: String, fingerprint: String)] = []
    @State private var knownHostsLines: [String] = []
    @State private var filterText: String = ""

    var body: some View {
        Form {
            Section {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Filter host or fingerprint...", text: $filterText)
                        .textFieldStyle(.plain)
                    if !filterText.isEmpty {
                        Button {
                            filterText = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                    }
                }
            }

            Section(t("Settings.Security.RDPCerts")) {
                if rdpCerts.isEmpty {
                    Text(t("Settings.Security.RDPCertsEmpty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(rdpCerts, id: \.endpoint) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.endpoint).font(.system(.body, design: .monospaced))
                                Text(item.fingerprint).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                TrustedRDPCertificates.remove(endpoint: item.endpoint)
                                reload()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Button(t("Settings.Security.RDPCertsClearAll"), role: .destructive) {
                        TrustedRDPCertificates.removeAll()
                        reload()
                    }
                }
            }

            Section(t("Settings.Security.HTTPSCerts")) {
                if httpCerts.isEmpty {
                    Text(t("Settings.Security.HTTPSCertsEmpty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(httpCerts, id: \.endpoint) { item in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.endpoint).font(.system(.body, design: .monospaced))
                                Text(item.fingerprint).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            Button(role: .destructive) {
                                TrustedCertificates.remove(endpoint: item.endpoint)
                                reload()
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Button(t("Settings.Security.HTTPSCertsClearAll"), role: .destructive) {
                        TrustedCertificates.removeAll()
                        reload()
                    }
                }
            }

            Section(t("Settings.Security.KnownHosts")) {
                if knownHostsLines.isEmpty {
                    Text(t("Settings.Security.KnownHostsEmpty"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    let entries = knownHostsLines.enumerated().map { KnownHostEntry(index: $0.offset, line: $0.element) }
                    let filteredEntries = filterText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                        ? entries
                        : entries.filter {
                            $0.rawLine.localizedCaseInsensitiveContains(filterText)
                        }
                    ForEach(filteredEntries) { entry in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.hostSummary)
                                    .font(.system(.body, design: .monospaced))
                                    .lineLimit(1)
                                if !entry.keySummary.isEmpty {
                                    Text(entry.keySummary)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            Spacer()
                            Button {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(entry.rawLine, forType: .string)
                            } label: {
                                Image(systemName: "doc.on.doc")
                            }
                            .buttonStyle(.borderless)
                            .help("Copy known_hosts entry")
                            Button(role: .destructive) {
                                removeKnownHostLine(at: entry.id)
                            } label: {
                                Image(systemName: "trash")
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    Button(t("Settings.Security.KnownHostsClearAll"), role: .destructive) {
                        clearKnownHosts()
                    }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear(perform: reload)
    }

    private func reload() {
        rdpCerts = TrustedRDPCertificates.allEntries()
        httpCerts = TrustedCertificates.allEntries()
        let path = TerminalContainer.appKnownHostsPath()
        if let content = try? String(contentsOfFile: path, encoding: .utf8) {
            knownHostsLines = content
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") }
        } else {
            knownHostsLines = []
        }
    }

    private func writeKnownHostsSecurely(_ body: String) {
        let path = TerminalContainer.appKnownHostsPath()
        let data = Data(body.utf8)
        FileManager.default.createFile(
            atPath: path,
            contents: data,
            attributes: [.posixPermissions: NSNumber(value: Int16(0o600))]
        )
    }

    private func removeKnownHostLine(at index: Int) {
        var updated = knownHostsLines
        guard updated.indices.contains(index) else { return }
        updated.remove(at: index)
        let body = updated.isEmpty ? "" : updated.joined(separator: "\n") + "\n"
        writeKnownHostsSecurely(body)
        reload()
    }

    private func clearKnownHosts() {
        writeKnownHostsSecurely("")
        reload()
    }
}
