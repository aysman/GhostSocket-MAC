// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import QuartzCore
import MRNGCore

private extension Notification.Name {
    static let editorWindowResetSize = Notification.Name("GhostSocket.EditorWindow.ResetSize")
}

/// Reads the editor size before SwiftUI creates and presents the sheet.
/// This prevents a visible second resize after the window is already on screen.
private enum EditorWindowSizeStore {
    static let minimumSize = NSSize(width: 760, height: 520)
    static let defaultSize = NSSize(width: 900, height: 620)

    static func storedSize(for storageKind: String) -> NSSize {
        let defaults = UserDefaults.standard
        let widthKey = "GhostSocket.EditorWindow.\(storageKind).Width"
        let heightKey = "GhostSocket.EditorWindow.\(storageKind).Height"

        let width = defaults.double(forKey: widthKey)
        let height = defaults.double(forKey: heightKey)

        guard width.isFinite,
              height.isFinite,
              width > 0,
              height > 0 else {
            return defaultSize
        }

        return NSSize(
            width: max(CGFloat(width), minimumSize.width),
            height: max(CGFloat(height), minimumSize.height)
        )
    }
}

/// Makes the SwiftUI sheet resizable and remembers a separate size for folders and connections.
private struct EditorSheetWindowConfigurator: NSViewRepresentable {
    let minimumSize: NSSize
    let defaultSize: NSSize
    let storageKind: String

    private var widthKey: String { "GhostSocket.EditorWindow.\(storageKind).Width" }
    private var heightKey: String { "GhostSocket.EditorWindow.\(storageKind).Height" }

    final class Coordinator {
        weak var window: NSWindow?
        var resizeObserver: NSObjectProtocol?
        var closeObserver: NSObjectProtocol?
        var resetObserver: NSObjectProtocol?
        var configuredKind: String?
        var animationGeneration: UInt = 0

        deinit { removeObservers() }

        func removeObservers() {
            for observer in [resizeObserver, closeObserver, resetObserver] {
                if let observer { NotificationCenter.default.removeObserver(observer) }
            }
            resizeObserver = nil
            closeObserver = nil
            resetObserver = nil
            window = nil
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        scheduleConfiguration(for: view, coordinator: context.coordinator)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        scheduleConfiguration(for: nsView, coordinator: context.coordinator)
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.animationGeneration &+= 1
        coordinator.removeObservers()
    }

    private func scheduleConfiguration(for view: NSView, coordinator: Coordinator) {
        DispatchQueue.main.async {
            guard let window = view.window else {
                DispatchQueue.main.async {
                    guard let window = view.window else { return }
                    configure(window, coordinator: coordinator)
                }
                return
            }
            configure(window, coordinator: coordinator)
        }
    }

    private func configure(_ window: NSWindow, coordinator: Coordinator) {
        window.styleMask.insert([.resizable, .titled, .closable])
        window.minSize = minimumSize
        window.contentMinSize = minimumSize
        if window.frame.width < minimumSize.width || window.frame.height < minimumSize.height {
            var frame = window.frame
            frame.size.width = max(frame.size.width, minimumSize.width)
            frame.size.height = max(frame.size.height, minimumSize.height)
            window.setFrame(frame, display: true)
        }
        let unlimitedSize = NSSize(
            width: CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        window.maxSize = unlimitedSize
        window.contentMaxSize = unlimitedSize
        window.contentResizeIncrements = NSSize(width: 1, height: 1)
        window.standardWindowButton(.zoomButton)?.isEnabled = true

        // The SwiftUI hosting view must not publish its current intrinsic size as
        // the maximum size of the sheet. Otherwise AppKit allows shrinking but
        // refuses enlargement beyond the size used when the sheet was opened.
        window.contentView?.setContentHuggingPriority(.defaultLow, for: .horizontal)
        window.contentView?.setContentHuggingPriority(.defaultLow, for: .vertical)

        if coordinator.window !== window || coordinator.configuredKind != storageKind {
            installObservers(on: window, coordinator: coordinator)
            coordinator.configuredKind = storageKind

            // The initial size is already supplied by EditorSheet before presentation.
            // Never resize or animate the sheet during its first configuration.
            coordinator.animationGeneration &+= 1
        }
    }

    private func installObservers(on window: NSWindow, coordinator: Coordinator) {
        coordinator.removeObservers()
        coordinator.window = window

        coordinator.resizeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: .main
        ) { _ in
            guard NSApp.isRunning else { return }
            if window.frame.width < minimumSize.width || window.frame.height < minimumSize.height {
                var frame = window.frame
                frame.size.width = max(frame.size.width, minimumSize.width)
                frame.size.height = max(frame.size.height, minimumSize.height)
                window.setFrame(frame, display: true)
            }
            saveSize(of: window)
        }

        coordinator.closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            guard NSApp.isRunning else { return }
            saveSize(of: window)
        }

        coordinator.resetObserver = NotificationCenter.default.addObserver(
            forName: .editorWindowResetSize, object: nil, queue: .main
        ) { notification in
            guard notification.userInfo?["storageKind"] as? String == storageKind else { return }
            UserDefaults.standard.removeObject(forKey: widthKey)
            UserDefaults.standard.removeObject(forKey: heightKey)
            coordinator.animationGeneration &+= 1
            let generation = coordinator.animationGeneration
            animate(defaultSize, in: window, generation: generation, coordinator: coordinator) {
                saveSize(of: window)
            }
        }
    }

    private func saveSize(of window: NSWindow) {
        let size = window.contentLayoutRect.size
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        UserDefaults.standard.set(Double(max(size.width, minimumSize.width)), forKey: widthKey)
        UserDefaults.standard.set(Double(max(size.height, minimumSize.height)), forKey: heightKey)
    }

    private func animate(
        _ requestedSize: NSSize,
        in window: NSWindow,
        generation: UInt,
        coordinator: Coordinator,
        completion: (() -> Void)? = nil
    ) {
        let visibleFrame = (window.screen ?? NSScreen.main)?.visibleFrame
        let maxContentSize: NSSize
        if let visibleFrame {
            maxContentSize = window.contentRect(forFrameRect: visibleFrame).size
        } else {
            maxContentSize = requestedSize
        }

        let contentSize = NSSize(
            width: min(max(requestedSize.width, minimumSize.width), maxContentSize.width),
            height: min(max(requestedSize.height, minimumSize.height), maxContentSize.height)
        )
        let currentFrame = window.frame
        var targetFrame = window.frameRect(forContentRect: NSRect(origin: .zero, size: contentSize))
        targetFrame.origin.x = currentFrame.midX - targetFrame.width / 2
        targetFrame.origin.y = currentFrame.midY - targetFrame.height / 2

        if let visibleFrame {
            targetFrame.origin.x = min(max(targetFrame.origin.x, visibleFrame.minX), visibleFrame.maxX - targetFrame.width)
            targetFrame.origin.y = min(max(targetFrame.origin.y, visibleFrame.minY), visibleFrame.maxY - targetFrame.height)
        }

        let unchanged = abs(currentFrame.width - targetFrame.width) < 0.5
            && abs(currentFrame.height - targetFrame.height) < 0.5
            && abs(currentFrame.minX - targetFrame.minX) < 0.5
            && abs(currentFrame.minY - targetFrame.minY) < 0.5
        guard !unchanged else { completion?(); return }

        guard window.isVisible else {
            window.setFrame(targetFrame, display: true)
            completion?()
            return
        }

        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.4
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            context.allowsImplicitAnimation = true
            window.animator().setFrame(targetFrame, display: true)
        } completionHandler: {
            guard coordinator.animationGeneration == generation else { return }
            completion?()
        }
    }
}

/// Royal TSX-style modal editor: categories on the left, form on the right,
/// Discard / Apply&Close buttons at the bottom of the window.
struct EditorSheet: View {
    @State private var isLoadingSecrets: Bool = false
    @EnvironmentObject var model: AppModel
    let nodeID: String

    enum Category: String, CaseIterable, Identifiable {
        case general, connection, credentials, appearance, advanced
        var id: String { rawValue }
        var symbol: String {
            switch self {
            case .general: return "doc.text"
            case .connection: return "network"
            case .credentials: return "key"
            case .appearance: return "paintpalette"
            case .advanced: return "slider.horizontal.3"
            }
        }
        var localizedName: String {
            switch self {
            case .general:    return t("Editor.Category.General")
            case .connection: return t("Editor.Category.Connection")
            case .credentials: return t("Editor.Category.Credentials")
            case .appearance: return t("Editor.Category.Appearance")
            case .advanced:   return t("Editor.Category.Advanced")
            }
        }
    }

    @State private var selectedCategory: Category = .general
    /// Snapshot taken on open; used by the Discard button.
    @State private var snapshot: [String: String] = [:]
    @State private var subtreeSnapshots: [String: [String: String]] = [:]
    @State private var passwordPlain: String = ""
    @State private var oobPasswordPlain = ""
    @State private var oobPasswordRevealed = false
    @State private var passwordRevealed: Bool = false
    @State private var originalPasswordPlain: String = ""
    @State private var dirtyAtOpen: Bool = false
    @State private var gatewayPasswordPlain: String = ""

    private let protocols = ["RDP", "SSH2", "SSH1", "Telnet", "VNC", "HTTP", "HTTPS", "IntApp"]

    private var node: MRNGNode? { model.node(byID: nodeID) }

    private var editorStorageKind: String {
        node?.isContainer == true ? "Folder" : "Connection"
    }

    private var initialWindowSize: NSSize {
        EditorWindowSizeStore.storedSize(for: editorStorageKind)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                categoryList
                    .frame(minWidth: 170, idealWidth: 200, maxWidth: 230)
                    .background(Color(NSColor.windowBackgroundColor).opacity(0.5))
                Divider()
                formArea
                    .frame(minWidth: 520, maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(
            minWidth: EditorWindowSizeStore.minimumSize.width,
            idealWidth: initialWindowSize.width,
            maxWidth: .infinity,
            minHeight: EditorWindowSizeStore.minimumSize.height,
            idealHeight: initialWindowSize.height,
            maxHeight: .infinity
        )
        .background {
            EditorSheetWindowConfigurator(
                minimumSize: EditorWindowSizeStore.minimumSize,
                defaultSize: EditorWindowSizeStore.defaultSize,
                storageKind: editorStorageKind
            )
            .frame(
            minWidth: EditorWindowSizeStore.minimumSize.width,
            idealWidth: initialWindowSize.width,
            maxWidth: .infinity,
            minHeight: EditorWindowSizeStore.minimumSize.height,
            idealHeight: initialWindowSize.height,
            maxHeight: .infinity
        )
        }
        .onAppear(perform: load)
    }

    // MARK: - Header

    @ViewBuilder private var header: some View {
        if let node {
            HStack(spacing: 10) {
                NodeIconView(node: node).frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(node.isContainer ? t("Editor.FolderSettings") : t("Editor.ConnectionSettings"))
                        .font(.headline)
                    Text(node.name)
                        .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer()
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
        }
    }

    // MARK: - Category list

    @ViewBuilder private var categoryList: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Category.allCases) { cat in
                Button {
                    selectedCategory = cat
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: cat.symbol).frame(width: 16)
                        Text(cat.localizedName)
                        Spacer()
                    }
                    .padding(.horizontal, 12).padding(.vertical, 7)
                    .background(selectedCategory == cat ? Color.accentColor.opacity(0.20) : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: 5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 6)
            }
            Spacer()
        }
        .padding(.vertical, 8)
    }

    // MARK: - Form

    @ViewBuilder private var formArea: some View {
        if let node {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    switch selectedCategory {
                    case .general:    generalSection(node)
                    case .connection: connectionSection(node)
                    case .credentials: credentialsSection(node)
                    case .appearance: appearanceSection(node)
                    case .advanced:   advancedSection(node)
                    }
                    Spacer(minLength: 0)
                }
                .padding(18)
                .frame(
                    maxWidth: .infinity,
                    alignment: .topLeading
                )
            }
        }
    }

    @ViewBuilder private func generalSection(_ node: MRNGNode) -> some View {
        sectionTitle(t("Editor.Category.General"))
        field(t("Editor.Field.Name"), attr(node, "Name"))
        field(t("Editor.Field.Description"), attr(node, "Descr", inherit: "InheritDescription"))
        if node.isContainer {
            Text(String(format: t("Editor.ItemsCount"), node.children.count))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder private func connectionSection(_ node: MRNGNode) -> some View {
        if node.isContainer {
            Text(t("Editor.ContainerNote")).foregroundStyle(.secondary)
        }
        sectionTitle(t("Editor.Category.Connection"))

        let protocolInherited =
            node.attributes["InheritProtocol"] == "true"

        let portInherited =
            node.attributes["InheritPort"] == "true"

        // Protocol always occupies its own row.
        HStack(alignment: .center, spacing: 10) {
            label(t("Editor.Field.Protocol"))

            Picker("", selection: protocolBinding(node)) {
                ForEach(protocols, id: \.self) {
                    Text($0).tag($0)
                }
            }
            .labelsHidden()
            .frame(
                minWidth: 120,
                idealWidth: 180,
                maxWidth: .infinity
            )
            .disabled(protocolInherited)
            .foregroundStyle(
                protocolInherited ? .secondary : .primary
            )

            inheritToggle(
                node,
                "Protocol",
                "InheritProtocol"
            ) {
                materializeInheritedValue(
                    node,
                    key: "Protocol",
                    inheritKey: "InheritProtocol"
                )
            }
            .frame(minWidth: 90, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        // Port always occupies its own row.
        HStack(alignment: .center, spacing: 10) {
            label(t("Editor.Field.Port"))

            TextField("", text: portBinding(node))
                .textFieldStyle(.roundedBorder)
                .frame(
                    minWidth: 80,
                    idealWidth: 120,
                    maxWidth: .infinity
                )
                .disabled(portInherited)
                .foregroundStyle(
                    portInherited ? .secondary : .primary
                )

            inheritToggle(
                node,
                "Port",
                "InheritPort"
            ) {
                materializeInheritedValue(
                    node,
                    key: "Port",
                    inheritKey: "InheritPort"
                )
            }
            .frame(minWidth: 90, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if !node.isContainer {
            field(t("Editor.Field.Host"), attr(node, "Hostname"))
        }
        if node.protocolType == "IntApp" {
            // mRemoteNG's ExtApp: the External Tool (Settings › Tools) to run, by name.
            inheritablePicker(t("Editor.Field.ExternalApp"), node, "ExtApp", "InheritExtApp", fallback: "",
                              options: [PickerOption("", t("Editor.ExternalAppNone"))]
                                + model.externalTools.map { PickerOption($0.name, $0.name) })
            Text(t("Editor.ExternalAppHint")).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if isSSH(node) {
            HStack(spacing: 8) {
                label(t("Editor.Field.JumpHost"))
                Picker("", selection: jumpBinding(node)) {
                    Text(t("Editor.JumpHost.Direct")).tag("")
                    ForEach(jumpCandidates(for: node), id: \.id) { candidate in
                        Text(jumpCandidateLabel(candidate)).tag(candidate.id)
                    }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
                Spacer()
            }
            Text(jumpHint(node))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        if isSSH(node) || node.isContainer {
            sshKeyRow(node)
        }
        inheritableField(t("Editor.Field.Panel"), node,
                         "Panel", "InheritPanel")
        // mRemoteNG's own RedirectDiskDrives: on Windows it exposes every local drive,
        // here it shares only the folder picked in Settings. Same attribute either way,
        // so the file still round-trips.
        HStack(spacing: 8) {
            label(t("Editor.Field.RedirectDiskDrives"))
            Toggle("", isOn: Binding(
                get: { node.redirectDiskDrives },
                set: { on in
                    if on {
                        let hasCustom = !node.redirectDiskDrivesCustom.isEmpty
                        node.attributes["RedirectDiskDrives"] = hasCustom ? "Custom" : "true"
                    } else {
                        node.attributes["RedirectDiskDrives"] = "false"
                    }
                    node.attributes["InheritRedirectDiskDrives"] = "false"
                    model.markDirty()
                }
            ))
                .labelsHidden()
                .disabled(node.attributes["InheritRedirectDiskDrives"] == "true")
            inheritToggle(node, "RedirectDiskDrives", "InheritRedirectDiskDrives")

            Spacer()
        }
        if node.redirectDiskDrives {
            HStack(spacing: 8) {
                label(t("Editor.Field.SharedFolder"))
                Text(sharedFolderLabel(node))
                    .foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Button(t("Settings.SharedFolderChoose")) {
                    let panel = NSOpenPanel()
                    panel.canChooseFiles = false
                    panel.canChooseDirectories = true
                    panel.allowsMultipleSelection = false
                    panel.prompt = t("Settings.SharedFolderChoose")
                    if panel.runModal() == .OK, let url = panel.url {
                        node.attributes["RedirectDiskDrivesCustom"] = url.path
                        node.attributes["InheritRedirectDiskDrivesCustom"] = "false"
                        // 2.8 spells "share a custom location" as this enum value; keep the
                        // two attributes consistent so mRemoteNG reads it the same way.
                        node.attributes["RedirectDiskDrives"] = "Custom"
                        node.attributes["InheritRedirectDiskDrives"] = "false"
                        model.markDirty()
                    }
                }
                .fixedSize()
                if !node.attributes["RedirectDiskDrivesCustom", default: ""].isEmpty {
                    Button(t("Settings.SharedFolderClear")) {
                        node.attributes["RedirectDiskDrivesCustom"] = ""
                        node.attributes["InheritRedirectDiskDrivesCustom"] = "false"
                        if node.attributes["RedirectDiskDrives"] == "Custom" {
                            node.attributes["RedirectDiskDrives"] = "true"
                        }
                        model.markDirty()
                    }

                }
                inheritToggle(node, "RedirectDiskDrivesCustom", "InheritRedirectDiskDrivesCustom") {
                    model.treeVersion &+= 1
                }
                .fixedSize()
                Spacer(minLength: 0)
            }
        }
        Text(sharedFolderHint(node))
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        // Folders too: that is where settings shared by many connections are set.
        if node.protocolType == "RDP" {
            displaySection(node)
            securitySection(node)
            gatewaySection(node)
        }
    }

    /// mRemoteNG's own Resolution and AutomaticResize, inheritable.
    @ViewBuilder private func displaySection(_ node: MRNGNode) -> some View {
        Divider().padding(.vertical, 4)
        sectionTitle(t("Editor.Display"))
        inheritablePicker(t("Editor.Field.Resolution"), node, "Resolution", "InheritResolution",
                          fallback: "FitToWindow",
                          options: [PickerOption("FitToWindow", t("Editor.Resolution.FitToWindow")),
                                    PickerOption("SmartSize", t("Editor.Resolution.SmartSize")),
                                    PickerOption("Fullscreen", t("Editor.Resolution.Fullscreen"))]
                            + Self.fixedResolutions.map { PickerOption("Res\($0)", $0.replacingOccurrences(of: "x", with: " × ")) })
        if node.resolution == "FitToWindow" {
            HStack(spacing: 8) {
                label("")
                Toggle(t("Editor.Field.AutomaticResize"),
                       isOn: boolAttr(node, "AutomaticResize", inherit: "InheritAutomaticResize"))
                    .disabled(node.attributes["InheritAutomaticResize"] == "true")
                inheritToggle(node, "AutomaticResize", "InheritAutomaticResize")

                Spacer()
            }
        }
        Text(t("Editor.ResolutionHint")).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// The fixed sizes mRemoteNG offers (its RDPResolutions enum, without the "Res").
    private static let fixedResolutions = [
        "800x600", "1024x768", "1152x864", "1280x800", "1280x1024", "1366x768", "1440x900",
        "1600x900", "1600x1200", "1680x1050", "1920x1080", "1920x1200", "2048x1536",
        "2560x1440", "2560x1600", "2560x2048", "3840x2160",
    ]

    /// mRemoteNG's RDPAuthenticationLevel: controls TLS certificate trust policy.
    @ViewBuilder private func securitySection(_ node: MRNGNode) -> some View {
        Divider().padding(.vertical, 4)
        sectionTitle("TLS / Server Authentication")
        inheritablePicker("Server Authentication", node,
                          "RDPAuthenticationLevel", "InheritRDPAuthenticationLevel", fallback: "NoAuth",
                          options: [
                            PickerOption("NoAuth", "Trust on First Use (TOFU / NoAuth)"),
                            PickerOption("WarnOnAuthFailure", "Warn & Prompt on Untrusted Certificate"),
                            PickerOption("AuthRequired", "Require Valid CA Certificate (Strict)")
                          ])
    }

    /// mRemoteNG's RD Gateway attributes, every one inheritable like on Windows.
    @ViewBuilder private func gatewaySection(_ node: MRNGNode) -> some View {
        Divider().padding(.vertical, 4)
        sectionTitle(t("Editor.Gateway"))
        inheritablePicker(t("Editor.Field.GatewayUsage"), node,
                          "RDGatewayUsageMethod", "InheritRDGatewayUsageMethod", fallback: "Never",
                          options: [PickerOption("Never", t("Editor.Gateway.Never")),
                                    PickerOption("Always", t("Editor.Gateway.Always")),
                                    PickerOption("Detect", t("Editor.Gateway.Detect"))])
        if node.gatewayUsageMethod != "Never" {
            inheritableField(t("Editor.Field.GatewayHost"), node, "RDGatewayHostname", "InheritRDGatewayHostname")
            inheritablePicker(t("Editor.Field.GatewayCredentials"), node,
                              "RDGatewayUseConnectionCredentials", "InheritRDGatewayUseConnectionCredentials",
                              fallback: "Yes",
                              options: [PickerOption("Yes", t("Editor.Gateway.SameCredentials")),
                                        PickerOption("No", t("Editor.Gateway.SeparateCredentials"))])
            if node.gatewayUseConnectionCredentials != "Yes" {
                inheritableField(t("Editor.Field.Username"), node, "RDGatewayUsername", "InheritRDGatewayUsername")
                inheritableField(t("Editor.Field.Domain"), node, "RDGatewayDomain", "InheritRDGatewayDomain")
                gatewayPasswordRow(node)
            }
        }
        Text(t("Editor.GatewayHint")).font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private func gatewayPasswordRow(_ node: MRNGNode) -> some View {
        let inheriting = node.attributes["InheritRDGatewayPassword"] == "true"
        HStack(spacing: 8) {
            label(t("Editor.Field.Password"))
            SecureField("", text: $gatewayPasswordPlain)
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 120, idealWidth: 190, maxWidth: 260)
                .disabled(inheriting)
                .onChange(of: gatewayPasswordPlain) { _, newValue in
                    // Same rules as the connection password: never write while inheriting,
                    // and keep what is stored if encryption fails.
                    guard !isLoadingSecrets, node.attributes["InheritRDGatewayPassword"] != "true" else { return }
                    guard let sealed = newValue.isEmpty ? "" : model.encrypt(newValue) else { return }
                    node.attributes["RDGatewayPassword"] = sealed
                    node.attributes["InheritRDGatewayPassword"] = "false"
                    model.markDirty()
                }
            inheritToggle(node, "RDGatewayPassword", "InheritRDGatewayPassword") {
                isLoadingSecrets = true
                gatewayPasswordPlain = model.decryptedGatewayPassword(for: node)
                DispatchQueue.main.async { isLoadingSecrets = false }
            }
            Spacer()
        }
    }

    struct PickerOption: Hashable {
        let value: String
        let label: String
        init(_ value: String, _ label: String) { self.value = value; self.label = label }
    }

    /// A picker over an inheritable attribute: shows the inherited value, read-only, while
    /// inheriting. A value it has no label for — written by a newer mRemoteNG — is listed as
    /// it is rather than shown as nothing.
    @ViewBuilder private func inheritablePicker(_ lbl: String, _ node: MRNGNode, _ key: String,
                                                _ inheritKey: String, fallback: String,
                                                options: [PickerOption]) -> some View {
        let inheriting = node.attributes[inheritKey] == "true"
        let raw = (inheriting ? node.resolved(key, inheritKey: inheritKey) : node.attributes[key]) ?? ""
        let value = raw.isEmpty ? fallback : raw
        let all = options.contains { $0.value == value } ? options : options + [PickerOption(value, value)]
        HStack(spacing: 8) {
            label(lbl)
            Picker("", selection: Binding(
                get: { value },
                set: { v in
                    node.attributes[key] = v
                    node.attributes[inheritKey] = "false"
                    model.markDirty()
                })) {
                ForEach(all, id: \.self) { Text($0.label).tag($0.value) }
            }
            .labelsHidden()
            .frame(minWidth: 140, idealWidth: 220, maxWidth: 340)
            .disabled(inheriting)
            inheritToggle(node, key, inheritKey)
            Spacer()
        }
    }

    /// Shows effective inherited values, but writes an explicit local override.
    /// A conventional inherited port follows a manual protocol change; a custom inherited
    /// port such as 2222 remains inherited and is never replaced with 22.
    private func protocolBinding(_ node: MRNGNode) -> Binding<String> {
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

    private func portBinding(_ node: MRNGNode) -> Binding<String> {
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
    private func materializeInheritedValue(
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

    private func isSSH(_ node: MRNGNode) -> Bool {
        node.protocolType == "SSH1" || node.protocolType == "SSH2"
    }

    @ViewBuilder
    private func sshKeyRow(_ node: MRNGNode) -> some View {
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
    private func sshKeyPermissionWarning(path: String) -> some View {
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
    private func jumpCandidates(for node: MRNGNode) -> [MRNGNode] {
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
    private func jumpCandidateLabel(_ node: MRNGNode) -> String {
        node.hostname.isEmpty ? node.name : "\(node.name) — \(node.hostname)"
    }

    private func jumpBinding(_ node: MRNGNode) -> Binding<String> {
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
    private func jumpHint(_ node: MRNGNode) -> String {
        let chain = node.jumpChain(resolve: { model.node(byID: $0) })
        guard !chain.isEmpty else {
            return node.jumpConnectionID.isEmpty ? t("Editor.JumpHostNone") : t("Editor.JumpHostMissing")
        }
        let route = (chain.map(\.name) + [node.name]).joined(separator: " → ")
        return String(format: t("Editor.JumpHostChain"), route)
    }

    /// The folder actually in effect for this node: its own (or inherited) value first,
    /// otherwise the app-wide fallback from Settings.
    private func sharedFolderLabel(_ node: MRNGNode) -> String {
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
    private func sharedFolderHint(_ node: MRNGNode) -> String {
        let own = node.redirectDiskDrivesCustom
        let fallback = UserDefaults.standard.string(forKey: "sharedFolderPath") ?? ""
        let effective = own.isEmpty ? fallback : own
        if effective.isEmpty { return t("Editor.RedirectDiskDrivesNoFolder") }
        let shown = (effective as NSString).abbreviatingWithTildeInPath
        return own.isEmpty
            ? String(format: t("Editor.RedirectDiskDrivesFallback"), shown)
            : String(format: t("Editor.RedirectDiskDrivesFolder"), shown)
    }

    @ViewBuilder private func credentialsSection(_ node: MRNGNode) -> some View {
        let passwordInherited = node.attributes["InheritPassword"] == "true"
        let hasParent = node.parent != nil
        let isVaultInherited = hasParent && node.attributes[MRNGNode.inheritCredentialIdAttribute] == "true"
        let effectiveVaultID = node.credentialID.trimmingCharacters(in: .whitespacesAndNewlines)
        let ownVaultID = (node.attributes[MRNGNode.credentialIdAttribute] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let activeVaultID = isVaultInherited ? effectiveVaultID : ownVaultID
        let usesVault = !activeVaultID.isEmpty
        let vaultSourceNode = node.resolvedVaultSourceNode

        sectionTitle(t("Editor.Category.Credentials"))

        HStack {
            label("Magazyn haseł")
            Picker("", selection: Binding(
                get: { activeVaultID },
                set: { newID in
                    if newID.isEmpty {
                        // Switching to custom credentials: detach vault and field inheritance
                        // and reload the password field in the editor from the XML file.
                        node.attributes[MRNGNode.credentialIdAttribute] = ""
                        node.attributes[MRNGNode.inheritCredentialIdAttribute] = "false"
                        if hasParent {
                            node.attributes["InheritUsername"] = "false"
                            node.attributes["InheritDomain"] = "false"
                            node.attributes["InheritPassword"] = "false"
                        }
                        isLoadingSecrets = true
                        passwordPlain = model.decrypt(node.encryptedPassword)
                        DispatchQueue.main.async { isLoadingSecrets = false }
                    } else {
                        node.attributes[MRNGNode.credentialIdAttribute] = newID
                        node.attributes[MRNGNode.inheritCredentialIdAttribute] = "false"
                        node.attributes["Username"] = ""
                        node.attributes["Domain"] = ""
                        node.attributes["Password"] = ""
                        node.attributes["InheritUsername"] = "false"
                        node.attributes["InheritDomain"] = "false"
                        node.attributes["InheritPassword"] = "false"
                        if node.isContainer {
                            node.propagateVaultInheritanceToChildren()
                        }
                    }
                    model.markDirty()
                }
            )) {
                Text("Własne / z pliku XML").tag("")
                ForEach(VaultStore.shared.credentials) { cred in
                    Text(cred.displayTitle).tag(cred.id.uuidString.lowercased())
                }
            }
            .labelsHidden()
            .disabled(isVaultInherited)

            Button {
                model.passwordManagerVisible = true
            } label: {
                Image(systemName: "key.fill")
            }
            .buttonStyle(.borderless)
            .help("Otwórz Menedżer haseł (⌘⇧P)")

            if hasParent {
                Toggle("Dziedzicz", isOn: Binding(
                    get: { node.attributes[MRNGNode.inheritCredentialIdAttribute] == "true" },
                    set: { inheritOn in
                        if inheritOn {
                            node.attributes[MRNGNode.inheritCredentialIdAttribute] = "true"
                            node.attributes[MRNGNode.credentialIdAttribute] = ""
                            node.attributes["Username"] = ""
                            node.attributes["Domain"] = ""
                            node.attributes["Password"] = ""
                            node.attributes["InheritUsername"] = "true"
                            node.attributes["InheritDomain"] = "true"
                            node.attributes["InheritPassword"] = "true"
                        } else {
                            // Disabling inheritance: materialize the active vault entry locally or fall back to custom credentials.
                            node.attributes[MRNGNode.inheritCredentialIdAttribute] = "false"
                            if !effectiveVaultID.isEmpty {
                                node.attributes[MRNGNode.credentialIdAttribute] = effectiveVaultID
                            } else {
                                node.attributes["InheritUsername"] = "false"
                                node.attributes["InheritDomain"] = "false"
                                node.attributes["InheritPassword"] = "false"
                            }
                        }
                        if node.isContainer {
                            node.propagateVaultInheritanceToChildren()
                        }
                        model.markDirty()
                    }
                ))
                .toggleStyle(.checkbox)
            }
            Spacer()
        }

        if usesVault {
            if VaultStore.shared.isLocked {
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").foregroundStyle(.orange)
                    Text("Magazyn haseł jest zablokowany.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Button("Odblokuj") { model.passwordManagerVisible = true }
                        .font(.caption)
                }
            } else if let cred = VaultStore.shared.credential(for: UUID(uuidString: activeVaultID)) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text("Używa z sejfu: \(cred.domain.isEmpty ? cred.username : "\(cred.domain)\(cred.username)")")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    if isVaultInherited, let src = vaultSourceNode, src.id != node.id {
                        HStack(spacing: 6) {
                            Image(systemName: "arrow.turn.down.right")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text("Dziedziczone z folderu: \(src.name)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            } else {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text("Nie znaleziono wybranego wpisu w sejfie.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            inheritableField(t("Editor.Field.Username"), node, "Username", "InheritUsername")
            inheritableField(t("Editor.Field.Domain"), node, "Domain", "InheritDomain")
            HStack {
                label(t("Editor.Field.Password"))
                Group {
                    if passwordRevealed {
                        TextField("", text: $passwordPlain)
                    } else {
                        SecureField("", text: $passwordPlain)
                    }
                }
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 120, idealWidth: 180, maxWidth: 240)
                .disabled(passwordInherited)
                .foregroundStyle(passwordInherited ? .secondary : .primary)
                .onChange(of: passwordPlain) { _, newValue in
                    guard !isLoadingSecrets, node.attributes["InheritPassword"] != "true" else { return }
                    guard let sealed = newValue.isEmpty ? "" : model.encrypt(newValue) else { return }
                    node.attributes["Password"] = sealed
                    node.attributes["InheritPassword"] = "false"
                    model.markDirty()
                }
                Button {
                    passwordRevealed.toggle()
                } label: { Image(systemName: passwordRevealed ? "eye.slash" : "eye") }
                .buttonStyle(.borderless)
                .fixedSize()
                .help(t(passwordRevealed ? "Editor.HidePassword" : "Editor.ShowPassword"))
                Button {
                    SecurePasteboard.copySecret(passwordPlain)
                } label: { Image(systemName: "doc.on.doc") }
                .buttonStyle(.borderless)
                .fixedSize()
                .help(t("Editor.CopyPassword"))
                .disabled(passwordPlain.isEmpty)
                Button {
                    if let s = NSPasteboard.general.string(forType: .string) {
                        passwordPlain = s.trimmingCharacters(in: .newlines)
                    }
                } label: { Image(systemName: "doc.on.clipboard") }
                .buttonStyle(.borderless)
                .fixedSize()
                .help(t("Editor.PastePassword"))
                .disabled(passwordInherited)
                inheritToggle(node, "Password", "InheritPassword") {
                    isLoadingSecrets = true
                    passwordPlain = model.decryptedPassword(for: node)
        oobPasswordPlain = model.decryptedOOBPassword(for: node)
                    DispatchQueue.main.async { isLoadingSecrets = false }
                }
                Spacer()
            }
        }

        Divider().padding(.vertical, 6)
        oobConsoleSection(node)
    }

    @ViewBuilder private func oobConsoleSection(_ node: MRNGNode) -> some View {
        let hasParent = node.parent != nil
        let oobInherited = hasParent && node.attributes[MRNGNode.inheritOobAttribute] == "true"
        let effectiveOOBEnabled = node.oobEnabled
        let effectiveOOBVaultID = node.oobCredentialID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let usesOOBVault = !effectiveOOBVaultID.isEmpty

        sectionTitle("Konsola OOB (dwuetapowe logowanie)")

        HStack(spacing: 10) {
            label("Tryb konsoli OOB")
            Toggle("Po zalogowaniu naciśnij Enter i zaloguj się do switcha", isOn: Binding(
                get: { effectiveOOBEnabled },
                set: { newValue in
                    node.attributes[MRNGNode.inheritOobAttribute] = "false"
                    node.attributes[MRNGNode.oobEnabledAttribute] = newValue ? "true" : "false"
                    model.markDirty()
                }
            ))
            .disabled(oobInherited)

            if hasParent {
                Toggle("Dziedzicz", isOn: Binding(
                    get: { oobInherited },
                    set: { inheritOn in
                        node.attributes[MRNGNode.inheritOobAttribute] = inheritOn ? "true" : "false"
                        isLoadingSecrets = true
                        oobPasswordPlain = model.decryptedOOBPassword(for: node)
                        DispatchQueue.main.async { isLoadingSecrets = false }
                        model.markDirty()
                    }
                ))
                .toggleStyle(.checkbox)
            }
            Spacer()
        }

        if effectiveOOBEnabled {
            HStack(spacing: 10) {
                label("Poświadczenia OOB")
                Picker("", selection: Binding(
                    get: { effectiveOOBVaultID },
                    set: { newID in
                        node.attributes[MRNGNode.inheritOobAttribute] = "false"
                        node.attributes[MRNGNode.oobCredentialIdAttribute] = newID
                        if !newID.isEmpty {
                            node.attributes[MRNGNode.oobUsernameAttribute] = ""
                            node.attributes[MRNGNode.oobPasswordAttribute] = ""
                        } else {
                            isLoadingSecrets = true
                            oobPasswordPlain = model.decrypt(node.oobEncryptedPassword)
                            DispatchQueue.main.async { isLoadingSecrets = false }
                        }
                        model.markDirty()
                    }
                )) {
                    Text("Własne / z pliku XML").tag("")
                    ForEach(VaultStore.shared.credentials) { cred in
                        Text(cred.displayTitle).tag(cred.id.uuidString.lowercased())
                    }
                }
                .labelsHidden()
                .frame(minWidth: 160, idealWidth: 220, maxWidth: 300)
                .disabled(oobInherited)
                Spacer()
            }

            if usesOOBVault {
                if VaultStore.shared.isLocked {
                    HStack(spacing: 8) {
                        label("")
                        Image(systemName: "lock.fill").foregroundStyle(.orange)
                        Text("Magazyn haseł jest zablokowany.").font(.caption).foregroundStyle(.secondary)
                    }
                } else if let cred = VaultStore.shared.credential(for: UUID(uuidString: effectiveOOBVaultID)) {
                    HStack(spacing: 8) {
                        label(t("Editor.Field.Username"))
                        Text(cred.username.isEmpty ? "—" : cred.username)
                            .font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                HStack(spacing: 10) {
                    label(t("Editor.Field.Username"))
                    TextField("", text: Binding(
                        get: { node.oobUsername },
                        set: { newVal in
                            node.attributes[MRNGNode.inheritOobAttribute] = "false"
                            node.attributes[MRNGNode.oobUsernameAttribute] = newVal
                            model.markDirty()
                        }
                    ))
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 120, idealWidth: 180, maxWidth: 240)
                    .disabled(oobInherited)
                    Spacer()
                }

                HStack {
                    label(t("Editor.Field.Password"))
                    Group {
                        if oobPasswordRevealed {
                            TextField("", text: $oobPasswordPlain)
                        } else {
                            SecureField("", text: $oobPasswordPlain)
                        }
                    }
                    .textFieldStyle(.roundedBorder)
                    .frame(minWidth: 120, idealWidth: 180, maxWidth: 240)
                    .disabled(oobInherited)
                    .onChange(of: oobPasswordPlain) { _, newValue in
                        guard !isLoadingSecrets, !oobInherited else { return }
                        guard let sealed = newValue.isEmpty ? "" : model.encrypt(newValue) else { return }
                        node.attributes[MRNGNode.inheritOobAttribute] = "false"
                        node.attributes[MRNGNode.oobPasswordAttribute] = sealed
                        model.markDirty()
                    }
                    Button {
                        oobPasswordRevealed.toggle()
                    } label: { Image(systemName: oobPasswordRevealed ? "eye.slash" : "eye") }
                    .buttonStyle(.borderless)
                    .fixedSize()
                    Spacer()
                }
            }
        }
    }

    @ViewBuilder private func appearanceSection(_ node: MRNGNode) -> some View {
        let inheriting = node.attributes["InheritIcon"] == "true"
        let currentIcon = node.icon
        let legacyOption: [String] = (!currentIcon.isEmpty && !IconLibrary.names.contains(currentIcon))
            ? [currentIcon] : []

        sectionTitle(t("Editor.Category.Appearance"))
        HStack(spacing: 8) {
            label(t("Editor.Field.Icon"))
            Picker("", selection: Binding(
                get: { currentIcon },
                set: { newIcon in
                    node.attributes["Icon"] = newIcon
                    node.attributes["InheritIcon"] = "false"
                    model.markDirty()
                    model.treeVersion &+= 1
                }
            )) {
                if !legacyOption.isEmpty {
                    ForEach(legacyOption, id: \.self) { legacy in
                        HStack(spacing: 6) {
                            if let img = IconLibrary.image(legacy) {
                                Image(nsImage: img).resizable().interpolation(.high).frame(width: 16, height: 16)
                            }
                            Text(legacy)
                        }.tag(legacy)
                    }
                    Divider()
                }
                ForEach(IconLibrary.Category.allCases, id: \.self) { category in
                    Section(category.rawValue) {
                        ForEach(IconLibrary.entries.filter { $0.category == category }) { entry in
                            HStack(spacing: 6) {
                                if let img = IconLibrary.image(entry.name) {
                                    Image(nsImage: img).resizable().interpolation(.high).frame(width: 16, height: 16)
                                }
                                Text(entry.name)
                            }.tag(entry.name)
                        }
                    }
                }
            }
            .labelsHidden()
            .frame(maxWidth: 280)
            .disabled(inheriting)

            inheritToggle(node, "Icon", "InheritIcon") {
                model.treeVersion &+= 1
            }
            Spacer()
        }
    }

    @ViewBuilder private func advancedSection(_ node: MRNGNode) -> some View {
        sectionTitle(t("Editor.Category.Advanced"))
        Text(t("Editor.AdvancedNote"))
            .foregroundStyle(.secondary).font(.callout)
        let keys = node.attributes.keys.sorted()
        VStack(alignment: .leading, spacing: 4) {
            ForEach(keys, id: \.self) { k in
                HStack(alignment: .top, spacing: 8) {
                    Text(k).font(.system(.callout, design: .monospaced))
                        .frame(width: 200, alignment: .leading).foregroundStyle(.secondary)
                    Text(node.attributes[k] ?? "")
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .lineLimit(1).truncationMode(.middle)
                    Spacer()
                }
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 10) {
            Button {
                let storageKind = node?.isContainer == true ? "Folder" : "Connection"
                NotificationCenter.default.post(
                    name: .editorWindowResetSize,
                    object: nil,
                    userInfo: ["storageKind": storageKind]
                )
            } label: {
                Label("Resetuj rozmiar", systemImage: "arrow.counterclockwise")
            }
            .help("Przywróć domyślny rozmiar tego typu okna")

            Spacer()
            Button(t("Editor.Discard")) { discard() }
                .keyboardShortcut(.cancelAction)
            Button(t("Editor.ApplyClose")) { apply() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .padding(12)
    }

    // MARK: - Lifecycle

    private func captureSubtreeSnapshots(from root: MRNGNode) -> [String: [String: String]] {
        var map: [String: [String: String]] = [root.id: root.attributes]
        for child in root.children {
            for (k, v) in captureSubtreeSnapshots(from: child) {
                map[k] = v
            }
        }
        return map
    }

    private func restoreSubtreeSnapshots(into root: MRNGNode, map: [String: [String: String]]) {
        if let saved = map[root.id] {
            root.attributes = saved
        }
        for child in root.children {
            restoreSubtreeSnapshots(into: child, map: map)
        }
    }

    private func load() {
        guard let node else { return }
        isLoadingSecrets = true
        snapshot = node.attributes
        subtreeSnapshots = captureSubtreeSnapshots(from: node)
        passwordPlain = model.decryptedPassword(for: node)
        originalPasswordPlain = passwordPlain
        gatewayPasswordPlain = model.decryptedGatewayPassword(for: node)
        oobPasswordPlain = model.decryptedOOBPassword(for: node)
        dirtyAtOpen = model.dirty
        DispatchQueue.main.async { isLoadingSecrets = false }
    }

    private func discard() {
        if let node {
            node.attributes = snapshot
            restoreSubtreeSnapshots(into: node, map: subtreeSnapshots)
            if !dirtyAtOpen {
                model.dirty = false
            }
            model.treeVersion &+= 1
        }
        model.editorVisible = false
    }

    private func apply() {
        // Changes are already in node.attributes (live binding); bump treeVersion so
        // the sidebar and bottom inspector refresh immediately upon closing.
        model.treeVersion &+= 1
        model.editorVisible = false
    }

    // MARK: - Helpers

    private func sectionTitle(_ s: String) -> some View {
        Text(s).font(.subheadline).bold().foregroundStyle(.secondary)
    }

    private func label(_ s: String) -> some View {
        Text(s)
            .font(.callout)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .frame(minWidth: 140, alignment: .trailing)
            .foregroundStyle(.secondary)
    }

    private func field(_ lbl: String, _ binding: Binding<String>) -> some View {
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
    @ViewBuilder private func inheritableField(_ lbl: String, _ node: MRNGNode,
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
    @ViewBuilder private func inheritToggle(_ node: MRNGNode, _ key: String, _ inheritKey: String,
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
    private func boolAttr(_ node: MRNGNode, _ key: String, inherit: String) -> Binding<Bool> {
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

    private func attr(_ node: MRNGNode, _ key: String, inherit: String? = nil) -> Binding<String> {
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

/// The panel at the bottom of the sidebar. Shows the connection selected in the TREE and
/// lets the fields you change most be edited in place, writing as you type — the same model
/// mRemoteNG uses for its docked property grid, which is fed only from the tree selection
/// (ConnectionTree.tvConnections_AfterSelect -> ConfigForm.SelectedTreeNode).
///
/// The full editor sheet stays for everything else. Two surfaces onto the same MRNGNode is
/// fine because it is a class — but both must call markDirty(), or the sidebar row keeps
/// showing the old name and the change looks lost.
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
