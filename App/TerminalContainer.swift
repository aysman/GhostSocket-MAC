// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import AppKit
import SwiftTerm
import MRNGCore

extension Notification.Name {
    static let ghostSocketReconnectTerminal = Notification.Name("ghostSocketReconnectTerminal")
}

enum CursorBlinkSpeed: String, CaseIterable, Identifiable {
    case off, slow, medium, fast
    var id: String { rawValue }
    /// Localized label used in Settings.
    var label: String {
        switch self {
        case .off:    return t("Blink.Off")
        case .slow:   return t("Blink.Slow")
        case .medium: return t("Blink.Medium")
        case .fast:   return t("Blink.Fast")
        }
    }
    /// Opacity-animation duration (auto-reverses). Only meaningful when != off.
    var duration: CFTimeInterval {
        switch self {
        case .off: return 0
        case .slow: return 1.2
        case .medium: return 0.7
        case .fast: return 0.3
        }
    }
}

/// Terminal with PuTTY-style behavior: copy-on-select + right-click paste.
///
/// In addition:
///   * **Auto-scroll while drag-selecting** when the cursor leaves the view
///     vertically. SwiftTerm sets `autoScrollDelta` in `mouseDragged` but does
///     not schedule the consuming timer (upstream bug). We schedule it here
///     and re-post a synthetic drag at each tick so the selection extends
///     over the newly-revealed lines.
///   * **Configurable cursor blink speed**. SwiftTerm hardcodes the animation
///     duration to 0.7s in `MacCaretView.updateAnimation`, so we locate the
///     caret subview in the view hierarchy and override its layer animation
///     directly. DECSCUSR is used for steady vs blink toggle.
///   * **Dynamic tab title** via OSC 0/1/2 — delegated to a `TerminalCoordinator`
///     stored on the SwiftUI Coordinator so that `setTerminalTitle` can flow
///     into the model and re-render the SessionTabBar.

@MainActor
final class TerminalHostCache {
    static let shared = TerminalHostCache()

    struct Entry {
        let host: SessionHostView<MRNGTerminalView>
        let coordinator: TerminalCoordinator
    }

    private var entries: [UUID: Entry] = [:]

    func entry(for sessionID: UUID) -> Entry? {
        entries[sessionID]
    }

    func store(host: SessionHostView<MRNGTerminalView>, coordinator: TerminalCoordinator, for sessionID: UUID) {
        entries[sessionID] = Entry(host: host, coordinator: coordinator)
    }

    func remove(for sessionID: UUID) {
        entries.removeValue(forKey: sessionID)
    }
}

final class TerminalCoordinator: NSObject, LocalProcessTerminalViewDelegate {
    var pendingReconnect: (() -> Void)?
    var reconnectObserver: NSObjectProtocol?
    var multiExecObserver: NSObjectProtocol?
    var reconnectHandler: ((Session) -> Void)?

    deinit {
        if let observer = reconnectObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = multiExecObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    var sessionKind: Session.Kind = .ssh
    var onTitleChange: (String) -> Void = { _ in }
    var onProcessExit: (Int32?) -> Void = { _ in }

    func sizeChanged(
        source: LocalProcessTerminalView,
        newCols: Int,
        newRows: Int
    ) {
    }

    func setTerminalTitle(
        source: LocalProcessTerminalView,
        title: String
    ) {
        onTitleChange(title)
    }

    func hostCurrentDirectoryUpdate(
        source: TerminalView,
        directory: String?
    ) {
    }

    func processTerminated(
        source: TerminalView,
        exitCode: Int32?
    ) {
        if let reconnect = pendingReconnect {
            pendingReconnect = nil
            DispatchQueue.main.async {
                reconnect()
            }
            return
        }

        if let code = exitCode, code != 0,
           (sessionKind == .ssh || sessionKind == .sftp),
           let term = source as? MRNGTerminalView {
            let tail = term.readTerminalTail(limit: 2000)
            let diag = GhostSocketSessionTerminationMessages.forSsh(exitCode: code, output: tail)
            term.feed(text: "\r\n\u{001B}[33m[\(diag.title)]\u{001B}[0m \(diag.message)\r\n")
        }
        onProcessExit(exitCode)
    }
}

struct TerminalContainer: NSViewRepresentable {

    let session: Session
    let isActive: Bool
    let fontSize: Double

    var theme: String = "Implicit"
    var cursorBlinkSpeed: CursorBlinkSpeed = .medium
    var optionAsMetaKey: Bool = false
    var scrollbackLines: Int = 100_000

    var onTitleChange: (String) -> Void = { _ in }
    var onEnded: () -> Void = {}
    var onMultiExecInput: ((ArraySlice<UInt8>) -> Void)? = nil

    func makeCoordinator() -> TerminalCoordinator {
        let coordinator = TerminalCoordinator()

        coordinator.onTitleChange = onTitleChange

        coordinator.onProcessExit = { _ in
            onEnded()
        }

        return coordinator
    }

    func makeNSView(context: Context) -> SessionHostView<MRNGTerminalView> {
        if let existing = TerminalHostCache.shared.entry(for: session.id) {
            let host = existing.host
            host.removeFromSuperview()
            host.isHidden = false
            host.alphaValue = 1.0
            host.isActive = isActive

            let term = host.content
            term.isHidden = false
            term.alphaValue = 1.0
            term.isActiveTab = isActive

            existing.coordinator.onTitleChange = onTitleChange
            existing.coordinator.onProcessExit = { _ in
                onEnded()
            }

            DispatchQueue.main.async { [weak host, weak term] in
                guard let host, let term else { return }
                host.isHidden = false
                term.isHidden = false
                if host.bounds.size != .zero {
                    term.frame = host.bounds
                }
                host.needsLayout = true
                host.layoutSubtreeIfNeeded()
                term.needsLayout = true
                term.layoutSubtreeIfNeeded()
                term.setNeedsDisplay(term.bounds)
                host.setNeedsDisplay(host.bounds)
            }
            return host
        }

        let term = MRNGTerminalView(
            frame: NSRect(x: 0, y: 0, width: 800, height: 480)
        )

        term.font = NSFont.monospacedSystemFont(
            ofSize: CGFloat(fontSize),
            weight: .regular
        )

        TerminalThemes.apply(theme, to: term)

        term.processDelegate = context.coordinator

        term.isActiveTab = isActive
        term.optionAsMetaKey = optionAsMetaKey
        term.applyScrollbackLines(scrollbackLines)

        context.coordinator.sessionKind = session.kind
        context.coordinator.onTitleChange = onTitleChange

        context.coordinator.onProcessExit = { _ in
            onEnded()
        }

        SessionViews.shared.register(session.id, term)
        term.logRecorder = SessionViews.shared.recorder(for: session.id)

        let host = SessionHostView(
            content: term,
            hiddenSizing: .whenActive
        )
        host.isActive = isActive

        let startProcessForSession: (Session, SSHTransportMode) -> Void = { [weak term] activeSession, transportMode in
            guard let term else { return }

            if (activeSession.kind == .ssh || activeSession.kind == .sftp),
               let validationError = SSHArgumentValidator.validateSession(activeSession) {
                term.feed(text: "\r\n\u{001B}[31m[Security]\u{001B}[0m \(validationError)\r\n")
                onEnded()
                return
            }

            // Arm credentials only for the real terminal process, never for a probe.
            if activeSession.kind == .ssh || activeSession.kind == .sftp || (activeSession.kind == .telnet && activeSession.oobEnabled) {
                let oobCreds: (username: String, password: String)? = activeSession.oobEnabled
                    ? (username: activeSession.oobUsername, password: activeSession.oobPassword)
                    : nil
                let stage1Answers: [(host: String, password: String)] = (activeSession.kind == .telnet)
                    ? []
                    : activeSession.hops.map { (host: $0.host, password: $0.password) }
                        + [(host: activeSession.node.hostname, password: activeSession.password)]
                let telnetStage1: (username: String, password: String)? = (activeSession.kind == .telnet && activeSession.oobEnabled)
                    ? (username: activeSession.node.username, password: activeSession.password)
                    : nil
                term.armPasswordPrompts(
                    stage1Answers,
                    oobCredentials: oobCreds,
                    telnetStage1Credentials: telnetStage1
                )
            }

            let launch = SSHLauncher.command(for: activeSession, transportMode: transportMode)
            term.startProcess(
                executable: launch.executable,
                args: launch.args,
                environment: launch.environment,
                execName: nil
            )
            launch.afterSpawn()

            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak term] in
                term?.applyCursorBlinkSpeed(cursorBlinkSpeed)
            }
        }

        let startProcess: (SSHTransportMode) -> Void = { transportMode in
            startProcessForSession(session, transportMode)
        }

        if (session.kind == .ssh || session.kind == .sftp),
           session.hops.isEmpty,
           SSHArgumentValidator.validateSession(session) == nil {
            let cacheKey = SSHLauncher.transportCacheKey(for: session)
            let mode = SSHTransportResolver.cachedMode(for: cacheKey) ?? .system
            startProcess(mode)
        } else {
            startProcess(.system)
        }

        context.coordinator.reconnectHandler = { [weak term, weak coordinator = context.coordinator] refreshedSession in
            guard let term else { return }
            let mode: SSHTransportMode
            if (refreshedSession.kind == .ssh || refreshedSession.kind == .sftp),
               refreshedSession.hops.isEmpty,
               SSHArgumentValidator.validateSession(refreshedSession) == nil {
                let cacheKey = SSHLauncher.transportCacheKey(for: refreshedSession)
                mode = SSHTransportResolver.cachedMode(for: cacheKey) ?? .system
            } else {
                mode = .system
            }
            let beginReconnect: () -> Void = {
                term.feed(text: "\r\n\u{001B}[90m--- Reconnecting... ---\u{001B}[0m\r\n")
                startProcessForSession(refreshedSession, mode)
            }
            if term.process.running {
                coordinator?.pendingReconnect = beginReconnect
                term.process.terminate()
            } else {
                beginReconnect()
            }
        }

        let sessionID = session.id
        context.coordinator.reconnectObserver = NotificationCenter.default.addObserver(
            forName: .ghostSocketReconnectTerminal,
            object: nil,
            queue: .main
        ) { [weak coordinator = context.coordinator] note in
            guard (note.object as? UUID) == sessionID else { return }
            let refreshed = (note.userInfo?["session"] as? Session) ?? session
            MainActor.assumeIsolated {
                coordinator?.reconnectHandler?(refreshed)
            }
        }


        context.coordinator.multiExecObserver = NotificationCenter.default.addObserver(
            forName: .ghostSocketMultiExecInput,
            object: nil,
            queue: .main
        ) { [weak term] note in
            guard let term,
                  let sourceID = note.userInfo?["sourceID"] as? UUID,
                  sourceID != sessionID,
                  let targetIDs = note.userInfo?["targetIDs"] as? [UUID],
                  targetIDs.contains(sessionID),
                  let bytes = note.userInfo?["bytes"] as? [UInt8],
                  term.process.running else { return }
            term.process.send(data: bytes[...])
        }

        TerminalHostCache.shared.store(host: host, coordinator: context.coordinator, for: session.id)
        return host
    }

    func updateNSView(
        _ host: SessionHostView<MRNGTerminalView>,
        context: Context
    ) {

        let term = host.content

        let desiredFont =
            NSFont.monospacedSystemFont(
                ofSize: CGFloat(fontSize),
                weight: .regular
            )

        if term.font.pointSize != desiredFont.pointSize {
            term.font = desiredFont
        }

        TerminalThemes.apply(theme, to: term)

        term.optionAsMetaKey = optionAsMetaKey
        term.applyScrollbackLines(scrollbackLines)
        host.isActive = isActive
        term.isActiveTab = isActive

        context.coordinator.sessionKind = session.kind
        context.coordinator.onTitleChange = onTitleChange

        context.coordinator.onProcessExit = { _ in
            onEnded()
        }

        term.applyCursorBlinkSpeed(cursorBlinkSpeed)

        host.isActive = isActive

        guard isActive else {
            return
        }

        DispatchQueue.main.async {

            guard let window = term.window else {
                return
            }

            if window.firstResponder is NSText {
                return
            }

            if window.firstResponder !== term {
                window.makeFirstResponder(term)
            }
        }
    }

    static func jumpArgs(_ session: Session) -> [String] {
        SSHLauncher.jumpArgs(session)
    }

    static func appKnownHostsPath() -> String {
        SSHLauncher.appKnownHostsPath()
    }
}

/// Non-interactive overlay view that highlights search matches directly over the terminal grid.
private final class SearchHighlightOverlayView: NSView {
    var matchRects: [CGRect] = []
    var activeMatchRect: CGRect?

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard !matchRects.isEmpty else { return }

        NSColor.systemYellow.withAlphaComponent(0.24).setFill()
        for rect in matchRects where rect != activeMatchRect {
            let path = NSBezierPath(roundedRect: rect, xRadius: 3, yRadius: 3)
            path.fill()
        }

        if let active = activeMatchRect {
            NSColor.systemOrange.withAlphaComponent(0.55).setFill()
            let activePath = NSBezierPath(roundedRect: active, xRadius: 3, yRadius: 3)
            activePath.fill()

            NSColor.systemYellow.setStroke()
            activePath.lineWidth = 1.5
            activePath.stroke()
        }
    }
}
