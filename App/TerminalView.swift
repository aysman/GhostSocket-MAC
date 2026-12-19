// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import SwiftUI
import SwiftTerm
import AppKit
import MRNGCore

/// Cursor blink speed for the embedded terminal. `off` = steady block, no blink.
extension Notification.Name {
    static let ghostSocketToggleTerminalFind = Notification.Name("pl.aysman.GhostSocket.toggleTerminalFind")
}

final class MRNGTerminalView: LocalProcessTerminalView, SessionPreviewing {

    let networkHighlighter = NetworkSyntaxHighlighter()
    private var syntaxHighlightScheduled = false

    /// What the terminal shows right now, drawn off screen — the tab may be hidden.
    func previewImage() -> CGImage? {
        guard bounds.width > 1, bounds.height > 1,
              let rep = bitmapImageRepForCachingDisplay(in: bounds) else { return nil }
        cacheDisplay(in: bounds, to: rep)
        return rep.cgImage
    }

    private var mouseMonitor: Any?
    var logRecorder: SessionLogRecorder?
    private static let maximumRecordingScrollbackLines = 1_000_000
    private var userScrollbackLimitBeforeRecording: Int?
    private var recordingBaselineByteOffset: Int = 0
    private var didInteractInsideTerminalForSelection = false
    private var lastKnownPasteboardChangeCount: Int = NSPasteboard.general.changeCount
    private var wheelMonitor: Any?
    private var wordMotionMonitor: Any?
    private var autoScrollTimer: Timer?
    private var lastDragWindowLocation: NSPoint?
    private var autoScrollLinesPerTick: Int = 0
    private var focusObserver: Any?
    private var currentBlinkSpeed: CursorBlinkSpeed = .medium
    private weak var cachedTerminal: Terminal?
    private weak var cachedCaretView: NSView?
    var isActiveTab = false {
        didSet {
            guard isActiveTab != oldValue else { return }
            if isActiveTab {
                installActiveEventMonitors()
                scheduleSyntaxHighlighting(immediate: true)
            } else {
                stopAutoScroll()
                isMouseDraggingSelection = false
                removeActiveEventMonitors()
            }
        }
    }
    /// Leftover fraction of a line from a precise (trackpad) scroll.
	private var preciseScrollRemainder: CGFloat = 0

	/// Leftover movement from Ctrl + precise scrolling.
	///
	/// Trackpads and Magic Mouse generate many small events during one gesture.
	/// The accumulated value is converted into one-point font-size changes.
	private var controlFontScrollRemainder: CGFloat = 0

	private static let minimumTerminalFontSize: Double = 8
	private static let maximumTerminalFontSize: Double = 28
	private static let defaultTerminalFontSize: Double = 13
	private static let controlFontScrollThreshold: CGFloat = 10

	private var configuredScrollbackLines = 0

    /// Applies the configured terminal history size without restarting
    /// the SSH, Telnet, SFTP or external-tool process.
    ///
    /// GhostSocket keeps at least 100,000 lines.
    func applyScrollbackLines(_ requestedLines: Int) {
        let normalized = max(100_000, requestedLines)

        // While session recording is active, preserve the user's new preference
        // and restore it once recording stops.
        if userScrollbackLimitBeforeRecording != nil {
            userScrollbackLimitBeforeRecording = normalized
            return
        }

        guard normalized != configuredScrollbackLines else {
            return
        }

        changeScrollback(normalized)
        configuredScrollbackLines = normalized
    }

    /// Expand scrollback to the maximum level during recording without per-chunk I/O overhead.
    func beginSessionRecording(recorder: SessionLogRecorder) {
        if userScrollbackLimitBeforeRecording == nil {
            userScrollbackLimitBeforeRecording = max(100_000, configuredScrollbackLines)
        }
        if configuredScrollbackLines < Self.maximumRecordingScrollbackLines {
            changeScrollback(Self.maximumRecordingScrollbackLines)
            configuredScrollbackLines = Self.maximumRecordingScrollbackLines
        }
        recordingBaselineByteOffset = getBufferAsData(kind: .active, encoding: .utf8).count
        logRecorder = recorder
    }

    /// Commit the recorded buffer slice to disk once data reception ends or the session closes,
    /// then restore the user's configured scrollback limit.
    func endSessionRecording(synchronous: Bool = false) {
        if let recorder = logRecorder, recorder.isRecording {
            let fullData = getBufferAsData(kind: .active, encoding: .utf8)
            let startOffset = min(recordingBaselineByteOffset, fullData.count)
            let slice = Data(fullData[startOffset..<fullData.count])
            recorder.commitSnapshot(data: slice, synchronous: synchronous)
        }
        logRecorder = nil
        recordingBaselineByteOffset = 0

        if let previousLimit = userScrollbackLimitBeforeRecording {
            userScrollbackLimitBeforeRecording = nil
            if configuredScrollbackLines != previousLimit {
                changeScrollback(previousLimit)
                configuredScrollbackLines = previousLimit
            }
        }
    }

    func finalizeSessionRecording() {
        endSessionRecording(synchronous: true)
    }


    // MARK: - Answering the password prompt
    //
    // ssh reads its password from the terminal on purpose, so that no script can supply
    // one. sshpass exists to get around that: it builds a pseudo-terminal, watches what ssh
    // writes to it, and types the password when it sees the prompt. Its own matcher is the
    // string "assword:", which catches both spellings — the whole trick is that plain.
    //
    // This app already owns the pseudo-terminal, so it is in the position sshpass has to
    // fabricate. Doing it here removes the external dependency, and keeps the password out
    // of another process entirely.

    /// One password still owed, and the machine it belongs to.
    private struct PendingAnswer {
        /// Host as ssh will name it in the prompt; "" when there is nothing to match on.
        let host: String
        let password: String
    }

    /// Passwords still owed, in the order ssh will ask for them: the jump hosts as it dials
    /// them, then the target.
    private var pendingAnswers: [PendingAnswer] = []
    /// After this, stop watching. Authentication is the first thing that happens; anything
    /// asking for a password later in the session is somebody else's business.
    private var promptDeadline: Date?
    /// Tail of what the remote has written, kept short — only the end of it can be a prompt.
    private var recentOutput = ""
    /// Tracks password submission attempts per host.
    private var answeredHostAttempts: [String: Int] = [:]
    /// State machine for two-stage OOB console authentication (Stage 1 -> Enter -> Stage 2: user + password).
    private struct OOBConsoleSequence {
        let stage1Username: String
        let stage1Password: String
        var stage1UserSent: Bool = false
        var stage1PassSent: Bool = false
        var stage1SnapshotAtSend: String = ""
        let username: String
        let password: String
        var enterSentCount: Int = 0
        var usernameSent: Bool = false
        var passwordSent: Bool = false
    }
    private var oobSequence: OOBConsoleSequence?
    private var oobWakeupGeneration: Int = 0

    func armPasswordPrompts(
        _ answers: [(host: String, password: String)],
        oobCredentials: (username: String, password: String)? = nil,
        telnetStage1Credentials: (username: String, password: String)? = nil
    ) {
        recentOutput = ""
        answeredHostAttempts = [:]
        oobWakeupGeneration += 1
        pendingAnswers = answers
            .filter { !$0.password.isEmpty }
            .map { PendingAnswer(host: $0.host, password: $0.password) }

        if let oob = oobCredentials, (!oob.username.isEmpty || !oob.password.isEmpty) {
            oobSequence = OOBConsoleSequence(
                stage1Username: telnetStage1Credentials?.username ?? "",
                stage1Password: telnetStage1Credentials?.password ?? "",
                username: oob.username,
                password: oob.password
            )
            // When Stage 1 requires no password (e.g., key-based SSH or raw TCP port),
            // schedule automatic serial line wakeup immediately after connection establishment.
            if pendingAnswers.isEmpty && (telnetStage1Credentials?.password.isEmpty ?? true) {
                scheduleOOBWakeupSeries(delayFirst: 1.2, delaySecond: 3.0)
            }
        } else {
            oobSequence = nil
        }
        promptDeadline = (pendingAnswers.isEmpty && oobSequence == nil) ? nil : Date().addingTimeInterval(35)
    }

    func disarmPasswordPrompt() {
        pendingAnswers = []
        oobSequence = nil
        oobWakeupGeneration += 1
        promptDeadline = nil
        recentOutput = ""
        answeredHostAttempts = [:]
    }

    private func scheduleOOBWakeupSeries(delayFirst: TimeInterval = 2.2, delaySecond: TimeInterval = 5.0) {
        oobWakeupGeneration += 1
        let gen = oobWakeupGeneration
        promptDeadline = Date().addingTimeInterval(40)

        // First serial console wakeup attempt after Stage 1 authentication completes.
        DispatchQueue.main.asyncAfter(deadline: .now() + delayFirst) { [weak self] in
            guard let self, self.oobWakeupGeneration == gen, var oob = self.oobSequence else { return }
            guard !oob.usernameSent, !oob.passwordSent else { return }
            let currentTail = self.readTerminalTail().trimmingCharacters(in: .whitespacesAndNewlines)
            let lastLine = currentTail.components(separatedBy: .newlines).last?.trimmingCharacters(in: .whitespaces) ?? currentTail
            let lowerLast = lastLine.lowercased()

            // Disarm automation if the OOB console server rejected credentials or reported an error.
            if lowerLast.contains("permission denied") || lowerLast.contains("authentication failed") {
                self.disarmPasswordPrompt()
                return
            }

            // Send Enter to wake the serial line once terminal output changes after Stage 1
            // or once the silent-port fallback delay elapses.
            oob.enterSentCount += 1
            self.oobSequence = oob
            self.send(txt: "\r")
        }

        // Fallback Enter keystroke for high-latency WAN links or slow-waking serial consoles.
        DispatchQueue.main.asyncAfter(deadline: .now() + delaySecond) { [weak self] in
            guard let self, self.oobWakeupGeneration == gen, var oob = self.oobSequence else { return }
            guard !oob.usernameSent, !oob.passwordSent else { return }
            let currentTail = self.readTerminalTail().trimmingCharacters(in: .whitespacesAndNewlines)
            let lastLine = currentTail.components(separatedBy: .newlines).last?.trimmingCharacters(in: .whitespaces) ?? currentTail
            let lowerLast = lastLine.lowercased()

            if lowerLast.contains("permission denied") || lowerLast.contains("authentication failed") {
                self.disarmPasswordPrompt()
                return
            }
            oob.enterSentCount += 1
            self.oobSequence = oob
            self.send(txt: "\r")
        }
    }

    private func handleOOBStage2Output(tail: String, lastLine: String, lowerLastLine: String) {
        guard var oob = oobSequence else { return }

        // 1. Handle optional Stage 1 Telnet authentication when the OOB server prompts before opening the port.
        if !oob.stage1Password.isEmpty && !oob.stage1PassSent {
            if !oob.stage1Username.isEmpty && !oob.stage1UserSent && isUsernamePrompt(lastLine: lastLine, lowerLastLine: lowerLastLine) {
                oob.stage1UserSent = true
                oobSequence = oob
                recentOutput = ""
                send(txt: oob.stage1Username + "\r")
                return
            }
            if isPasswordPrompt(lastLine: lastLine, lowerLastLine: lowerLastLine) {
                oob.stage1PassSent = true
                oob.stage1SnapshotAtSend = tail
                oobSequence = oob
                recentOutput = ""
                send(txt: oob.stage1Password + "\r")
                scheduleOOBWakeupSeries(delayFirst: 2.2, delaySecond: 5.0)
                return
            }
            return
        }

        // 2. Screen-change trigger for low/medium-latency links:
        // As soon as new output arrives after Stage 1 password submission and no longer ends with
        // the Stage 1 Password prompt, send Enter immediately to wake the target console.
        if oob.enterSentCount == 0 && !oob.stage1SnapshotAtSend.isEmpty && tail != oob.stage1SnapshotAtSend {
            let lower = lowerLastLine
            if lower.contains("permission denied") || lower.contains("authentication failed") {
                disarmPasswordPrompt()
                return
            }
            if !isPasswordPrompt(lastLine: lastLine, lowerLastLine: lower) {
                oob.enterSentCount += 1
                oobSequence = oob
                send(txt: "\r")
            }
        }

        // Prevent premature Stage 2 input before the serial port wakeup keystroke is sent.
        guard oob.enterSentCount > 0 else {
            return
        }

        // Disarm immediately once the target device shell prompt appears after Stage 2 login.
        if oob.passwordSent && (lastLine.hasSuffix(">") || lastLine.hasSuffix("#") || lastLine.hasSuffix("$")) {
            disarmPasswordPrompt()
            return
        }

        // Some Cisco/serial devices prompt "Press RETURN to get started" before presenting login.
        if !oob.usernameSent && !oob.passwordSent && (
            lowerLastLine.contains("press return to get started") ||
            lowerLastLine.contains("press enter to continue")
        ) {
            oob.enterSentCount += 1
            oobSequence = oob
            recentOutput = ""
            send(txt: "\r")
            return
        }

        // Stage 2 Step A: submit target device username (login: / Username: / User:).
        if !oob.usernameSent && !oob.username.isEmpty && isUsernamePrompt(lastLine: lastLine, lowerLastLine: lowerLastLine) {
            oob.usernameSent = true
            oobSequence = oob
            recentOutput = ""
            promptDeadline = Date().addingTimeInterval(20)
            send(txt: oob.username + "\r")
            return
        }

        // Stage 2 Step B: submit target device password (Password: / Passcode:).
        // When an OOB username is configured, require usernameSent == true first so Stage 2 password
        // is never sent into a lingering Stage 1 Password prompt.
        let readyForOOBPassword = oob.username.isEmpty || oob.usernameSent
        if readyForOOBPassword && !oob.passwordSent && !oob.password.isEmpty && isPasswordPrompt(lastLine: lastLine, lowerLastLine: lowerLastLine) {
            oob.passwordSent = true
            oobSequence = oob
            recentOutput = ""
            send(txt: oob.password + "\r")
            disarmPasswordPrompt()
        }
    }

    private func isUsernamePrompt(lastLine: String, lowerLastLine: String) -> Bool {
        guard lastLine.count <= 120 else { return false }
        return lowerLastLine == "username:" ||
            lowerLastLine == "login:" ||
            lowerLastLine == "login as:" ||
            lowerLastLine == "user:" ||
            lowerLastLine == "user name:" ||
            lowerLastLine.hasSuffix(" username:") ||
            lowerLastLine.hasSuffix(" login:") ||
            lowerLastLine.hasSuffix(" login as:") ||
            lowerLastLine.hasSuffix(" user:")
    }

    private func isPasswordPrompt(lastLine: String, lowerLastLine: String) -> Bool {
        guard lastLine.count <= 120, !lowerLastLine.contains("passphrase") else { return false }
        return lowerLastLine == "password:" ||
            lowerLastLine == "passcode:" ||
            lowerLastLine.hasSuffix("'s password:") ||
            lowerLastLine.hasSuffix(" password:") ||
            lowerLastLine.hasSuffix(" passcode:")
    }

    private func terminalInstance() -> Terminal? {
        if let cachedTerminal { return cachedTerminal }
        var current: Mirror? = Mirror(reflecting: self)
        while let mirror = current {
            if let term = mirror.children.first(where: { $0.label == "terminal" })?.value as? Terminal {
                cachedTerminal = term
                return term
            }
            current = mirror.superclassMirror
        }
        return nil
    }

    private var isMouseDraggingSelection = false
    private var trailingHighlightWorkItem: DispatchWorkItem?
    private var lastHighlightUptime: TimeInterval = 0
    private static let highlightBurstInterval: TimeInterval = 0.04

    func applySyntaxHighlightingNow() {
        guard Preferences.shared.networkSyntaxHighlighting,
              !isMouseDraggingSelection,
              let term = terminalInstance() else { return }
        lastHighlightUptime = ProcessInfo.processInfo.systemUptime
        if networkHighlighter.highlightVisibleRows(in: term) {
            showCursor(source: term)
            needsDisplay = true
        }
    }

    private func scheduleSyntaxHighlighting(immediate: Bool = false) {
        guard Preferences.shared.networkSyntaxHighlighting else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = now - lastHighlightUptime

        if (immediate || elapsed >= Self.highlightBurstInterval), !syntaxHighlightScheduled {
            syntaxHighlightScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.syntaxHighlightScheduled = false
                self.applySyntaxHighlightingNow()
            }
        }

        trailingHighlightWorkItem?.cancel()
        let delay = (immediate || elapsed >= Self.highlightBurstInterval) ? 0.016 : Self.highlightBurstInterval
        let work = DispatchWorkItem { [weak self] in
            self?.applySyntaxHighlightingNow()
        }
        trailingHighlightWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func installOutputHandler() {
        setProcessOutputHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.scheduleSyntaxHighlighting()
                try? await Task.sleep(nanoseconds: 250_000_000)
                self?.answerPromptIfPresent()
            }
        }
    }

    private func answerPromptIfPresent() {
        guard (!pendingAnswers.isEmpty || oobSequence != nil), let deadline = promptDeadline else { return }
        guard Date() < deadline else { disarmPasswordPrompt(); return }

        let screenText = readTerminalTail()
        guard !screenText.isEmpty else { return }

        recentOutput = screenText
        if recentOutput.count > 300 { recentOutput = String(recentOutput.suffix(300)) }

        let tail = recentOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let lastLine = tail.components(separatedBy: .newlines).last?.trimmingCharacters(in: .whitespaces) ?? tail
        let lowerLastLine = lastLine.lowercased()

        // Once Stage 1 SSH password prompts are cleared, delegate all remaining output to Stage 2 OOB.
        if pendingAnswers.isEmpty && oobSequence != nil {
            handleOOBStage2Output(tail: tail, lastLine: lastLine, lowerLastLine: lowerLastLine)
            return
        }

        // Detecting a shell prompt completes Stage 1: wake the OOB line with Enter, or disarm in standard mode.
        if tail.contains("Last login:") || lastLine.hasSuffix("$") || lastLine.hasSuffix("#") || lastLine.hasSuffix(">") {
            if oobSequence != nil {
                pendingAnswers = []
                recentOutput = ""
                scheduleOOBWakeupSeries(delayFirst: 1.0, delaySecond: 2.6)
            } else {
                disarmPasswordPrompt()
            }
            return
        }

        guard isPasswordPrompt(lastLine: lastLine, lowerLastLine: lowerLastLine) else { return }

        let index: Int
        if let matched = pendingAnswers.firstIndex(where: { !$0.host.isEmpty && lowerLastLine.contains($0.host.lowercased()) }) {
            index = matched
        } else if answeredHostAttempts.isEmpty && pendingAnswers.count == 1 {
            index = 0
        } else {
            disarmPasswordPrompt()
            return
        }

        let answer = pendingAnswers[index]
        let key = answer.host.lowercased()
        guard (answeredHostAttempts[key] ?? 0) == 0 else {
            disarmPasswordPrompt()
            return
        }
        answeredHostAttempts[key] = 1

        pendingAnswers.removeFirst(index + 1)
        recentOutput = ""
        if pendingAnswers.isEmpty {
            if var oob = oobSequence {
                // Capture terminal buffer snapshot at Stage 1 password submission and schedule adaptive OOB wakeup.
                oob.stage1SnapshotAtSend = tail
                oobSequence = oob
                scheduleOOBWakeupSeries(delayFirst: 2.2, delaySecond: 5.0)
            } else {
                disarmPasswordPrompt()
            }
        } else {
            promptDeadline = Date().addingTimeInterval(15)
        }
        send(txt: answer.password + "\r")
    }

    func readTerminalTail(limit: Int = 400) -> String {
        let data = getBufferAsData(kind: .active, encoding: .utf8)
        let text = String(decoding: data, as: UTF8.self)
        return String(text.suffix(limit))
    }

    // Execute a native SwiftTerm buffer search and highlight all visible matches in the terminal renderer.
    func performNativeSearch(query: String, caseSensitive: Bool, forward: Bool = true) -> (index: Int, total: Int) {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            clearBufferSearchHighlights()
            return (0, 0)
        }

        highlightsAllSearchMatches = true
        searchMatchBackgroundColor = NSColor.systemYellow.withAlphaComponent(0.32)
        searchMatchForegroundColor = nil

        let options = SearchOptions(caseSensitive: caseSensitive, regex: false, wholeWord: false)
        let found = forward
            ? findNext(trimmed, options: options, scrollToResult: true)
            : findPrevious(trimmed, options: options, scrollToResult: true)

        guard found else {
            return (0, 0)
        }

        let summary = searchMatchSummary(trimmed, options: options, limit: 100_000)
        return (max(1, summary.index), max(1, summary.total))
    }

    // Clear all native SwiftTerm search highlights and selection.
    func clearBufferSearchHighlights() {
        highlightsAllSearchMatches = false
        clearSearch()
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        installOutputHandler()
        setupPuttyMouse()
        installFocusObserver()
    }
    required init?(coder: NSCoder) {
        super.init(coder: coder)
        installOutputHandler()
        setupPuttyMouse()
        installFocusObserver()
    }

    private func setupPuttyMouse() {
        let rightClick = NSClickGestureRecognizer(target: self, action: #selector(showContextMenu(_:)))
        rightClick.buttonMask = 0x2 // right button only
        addGestureRecognizer(rightClick)
    }

    private func installActiveEventMonitors() {
        guard mouseMonitor == nil, wheelMonitor == nil, wordMotionMonitor == nil else { return }

        mouseMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseUp, .leftMouseDragged]
        ) { [weak self] event in
            guard let self, self.isActiveTab, event.window === self.window else { return event }
            switch event.type {
            case .leftMouseDown:
                let insideTerminal = self.hitTestIsMine(event)
                self.didInteractInsideTerminalForSelection = insideTerminal
                if event.modifierFlags.contains(.shift), self.allowMouseReporting, insideTerminal {
                    self.shiftSelecting = true
                    self.allowMouseReporting = false
                }
            case .leftMouseUp:
                let wasDragging = self.isMouseDraggingSelection
                let startedInside = self.didInteractInsideTerminalForSelection
                let endedInside = self.hitTestIsMine(event)
                if self.shiftSelecting {
                    self.shiftSelecting = false
                    self.allowMouseReporting = true
                }
                self.isMouseDraggingSelection = false
                self.didInteractInsideTerminalForSelection = false
                self.stopAutoScroll()
                // Only copy selection when the user actively dragged/clicked inside the terminal;
                // never overwrite an external system clipboard when returning focus to GhostSocket.
                if startedInside && (wasDragging || endedInside) {
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if self.selectionActive,
                           let text = self.getSelection(), !text.isEmpty {
                            let pb = NSPasteboard.general
                            pb.clearContents()
                            pb.setString(text, forType: .string)
                            self.lastKnownPasteboardChangeCount = pb.changeCount
                        }
                        self.scheduleSyntaxHighlighting(immediate: true)
                    }
                }
            case .leftMouseDragged:
                self.isMouseDraggingSelection = true
                self.handleDragForAutoScroll(event: event)
            default:
                break
            }
            return event
        }

        wheelMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.scrollWheel]
        ) { [weak self] event in
            guard let self,
                  self.isActiveTab,
                  event.window === self.window,
                  self.hitTestIsMine(event) else {
                return event
            }

            let modifiers = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)

            if modifiers.contains(.control) {
                self.handleControlFontScroll(event)
                return nil
            }

            self.controlFontScrollRemainder = 0
            self.scheduleSyntaxHighlighting()

            return self.handleScroll(event) ? nil : event
        }

        installKeyFixes()
    }

    private func removeActiveEventMonitors() {
        if let m = mouseMonitor { NSEvent.removeMonitor(m); mouseMonitor = nil }
        if let m = wheelMonitor { NSEvent.removeMonitor(m); wheelMonitor = nil }
        if let m = wordMotionMonitor { NSEvent.removeMonitor(m); wordMotionMonitor = nil }
    }

    // MARK: - Right-click context menu

    @objc private func showContextMenu(_ recognizer: NSClickGestureRecognizer) {
        let location = recognizer.location(in: self)
        buildContextMenu().popUp(positioning: nil, at: location, in: self)
    }

    /// True while a Shift-drag is in progress, during which mouse reporting is suppressed.
    private var shiftSelecting = false
	/// Handles Ctrl + mouse wheel, Magic Mouse and trackpad scrolling.
	///
	/// `scrollingDeltaY` is used in the direction supplied by AppKit.
	/// No fixed physical wheel direction is assumed and the value is not
	/// inverted again by GhostSocket.
	private func handleControlFontScroll(_ event: NSEvent) {
		let delta: CGFloat

		if event.scrollingDeltaY != 0 {
			delta = event.scrollingDeltaY
		} else {
			delta = event.deltaY
		}

		guard delta != 0 else {
			return
		}

		if event.hasPreciseScrollingDeltas {
			if event.phase == .began {
				controlFontScrollRemainder = 0
			}

			controlFontScrollRemainder += delta

			while controlFontScrollRemainder >=
					Self.controlFontScrollThreshold {
				changeTerminalFontSize(by: 1)

            controlFontScrollRemainder -=
					Self.controlFontScrollThreshold
			}

			while controlFontScrollRemainder <=
					-Self.controlFontScrollThreshold {
				changeTerminalFontSize(by: -1)

				controlFontScrollRemainder +=
					Self.controlFontScrollThreshold
			}

			if event.phase == .ended ||
				event.phase == .cancelled {
				controlFontScrollRemainder = 0
			}
		} else {
			controlFontScrollRemainder = 0

			changeTerminalFontSize(
				by: delta > 0 ? 1 : -1
			)
		}
	}

	/// Changes the shared preference and immediately updates this terminal.
	///
	/// The SSH process remains running and the scrollback buffer is preserved.
	private func changeTerminalFontSize(by step: Int) {
		let preferences = Preferences.shared

		let newSize = min(
			Self.maximumTerminalFontSize,
			max(
				Self.minimumTerminalFontSize,
				preferences.terminalFontSize + Double(step)
			)
		)

		guard newSize != preferences.terminalFontSize else {
			return
		}

		preferences.terminalFontSize = newSize
		applyTerminalFontSize(newSize)
	}

	/// Handles Ctrl + 0.
	private func resetTerminalFontSize() {
		controlFontScrollRemainder = 0

		Preferences.shared.terminalFontSize =
			Self.defaultTerminalFontSize

		applyTerminalFontSize(
			Self.defaultTerminalFontSize
		)
	}

	/// Applies the new size to the current terminal without restarting SSH.
	private func applyTerminalFontSize(_ size: Double) {
		let desiredFont = NSFont.monospacedSystemFont(
			ofSize: CGFloat(size),
			weight: .regular
		)

		guard font.pointSize != desiredFont.pointSize else {
			return
		}

		font = desiredFont
		needsLayout = true
		needsDisplay = true
	}
	
    private func hitTestIsMine(_ event: NSEvent) -> Bool {
        bounds.contains(convert(event.locationInWindow, from: nil))
    }

    /// Option+Left / Option+Right as word motion, for when Option is not acting as Meta.
    ///
    /// With Meta off, Option belongs to the keyboard layout: that is the whole point, since
    /// on a Turkish, German or Polish layout it is how you type `@`, `[` or `{`. But AppKit
    /// then turns Option+arrow into `moveWordLeft:`, a selector SwiftTerm does not answer,
    /// and word jumping — which no layout needs Option for — would be lost with it. These
    /// two are sent by hand so both things can be true at once. SwiftTerm's keyDown is
    /// `public`, not `open`, so a monitor is the only way in.
    private func installKeyFixes() {
        wordMotionMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            guard let self, self.isActiveTab, event.window === self.window else { return event }
			let modifiers = event.modifierFlags
				.intersection(.deviceIndependentFlagsMask)

            // Intercept Cmd+F across the active session window so SwiftTerm never swallows it.
            if modifiers.intersection([.control, .option, .command, .shift]) == .command,
               (event.charactersIgnoringModifiers?.lowercased() == "f" || event.keyCode == 3) {
                NotificationCenter.default.post(name: .ghostSocketToggleTerminalFind, object: nil)
                return nil
            }

			let shortcutModifiers = modifiers.intersection([
				.control,
				.option,
				.command,
				.shift
			])

			let isControlOnly =
				shortcutModifiers == .control

			let isZeroKey =
				event.charactersIgnoringModifiers == "0" ||
				event.keyCode == 29 ||
				event.keyCode == 82

			if self.window?.firstResponder === self,
				isControlOnly,
				isZeroKey {
				 self.resetTerminalFontSize()
				 return nil
			}
            // Any key at all ends the one-shot password answer, whatever else this monitor
            // decides to do with the event afterwards.
            if self.window?.firstResponder === self { self.disarmPasswordPrompt() }
            guard !self.optionAsMetaKey,
                  self.window?.firstResponder === self,
                  modifiers == .option
            else { return event }
            switch event.keyCode {
            case 123: self.send(txt: "\u{1b}b"); return nil   // Left
            case 124: self.send(txt: "\u{1b}f"); return nil   // Right
            default:  return event
            }
        }
    }

    /// Wheel on the alternate screen. SwiftTerm scrolls its own scrollback and never looks
    /// at the terminal state — but the alternate screen, which `mc`, `less` and `vim` run
    /// on, HAS no scrollback, so the wheel did nothing at all and the only way through a
    /// file was Page Down. Send cursor keys there, which is what those programs expect.
    ///
    /// Returns true when the event was handled and should not reach SwiftTerm.
    private func handleScroll(_ event: NSEvent) -> Bool {
        // TODO: `getTerminal()` is unavailable and `terminal` is internal in this SwiftTerm version.
        return false
    }

    /// Cmd+V. SwiftTerm's own `paste` wraps the text in bracketed-paste markers but never
    /// converts the line endings, so it hits the same problem as the right-click path.
    override func paste(_ sender: Any) {
        if let text = NSPasteboard.general.string(forType: .string), !text.isEmpty {
            pasteIntoTerminal(text)
        }
    }

    // MARK: - Auto-scroll during drag selection

    private func handleDragForAutoScroll(event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        lastDragWindowLocation = event.locationInWindow
        // NSView is non-flipped: y=0 is bottom. Below view → pt.y < 0.
        // Above view → pt.y > bounds.height.
        let edgeMargin: CGFloat = 6
        if pt.y < edgeMargin {
            let dist = max(0, edgeMargin - pt.y)
            autoScrollLinesPerTick = max(1, Int(dist / 10) + 1)
            startAutoScrollIfNeeded()
        } else if pt.y > bounds.height - edgeMargin {
            let dist = max(0, pt.y - (bounds.height - edgeMargin))
            autoScrollLinesPerTick = -max(1, Int(dist / 10) + 1)
            startAutoScrollIfNeeded()
        } else {
            stopAutoScroll()
        }
    }

    private func startAutoScrollIfNeeded() {
        if autoScrollTimer != nil { return }
        autoScrollTimer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tickAutoScroll()
            }
        }
    }

    private func stopAutoScroll() {
        autoScrollTimer?.invalidate()
        autoScrollTimer = nil
        autoScrollLinesPerTick = 0
    }

    private func tickAutoScroll() {
        let n = autoScrollLinesPerTick
        if n == 0 { return }
        if n > 0 { scrollDown(lines: n) } else { scrollUp(lines: -n) }
        // Post a synthetic drag at the same window location. After the scroll the
        // row-buffer under the cursor has changed, so SwiftTerm.dragExtend will
        // extend the selection by N rows. We can't call super.mouseDragged because
        // it's `public` (not `open`).
        guard let win = window, let loc = lastDragWindowLocation else { return }
        if let synth = NSEvent.mouseEvent(
            with: .leftMouseDragged,
            location: loc,
            modifierFlags: [],
            timestamp: ProcessInfo.processInfo.systemUptime,
            windowNumber: win.windowNumber,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1.0
        ) {
            NSApp.postEvent(synth, atStart: false)
        }
    }

    // MARK: - Cursor blink speed

    /// Applies the blink speed. Off → DECSCUSR steady block. Slow/Medium/Fast →
    /// DECSCUSR blink block + custom CABasicAnimation on the caret subview.
    func applyCursorBlinkSpeed(_ speed: CursorBlinkSpeed) {
        currentBlinkSpeed = speed
        // DECSCUSR: 2 = steady block, 1 = blink block.
        let code: String = (speed == .off) ? "\u{1B}[2 q" : "\u{1B}[1 q"
        feed(text: code)
        DispatchQueue.main.async { [weak self] in self?.reapplyCursorAnimation() }
    }

    private func resolveCaretView() -> NSView? {
        if let cachedCaretView, cachedCaretView.superview != nil {
            return cachedCaretView
        }
        if let cv = subviews.first(where: { String(describing: type(of: $0)).contains("CaretView") }) {
            cachedCaretView = cv
            return cv
        }
        return nil
    }

    private func reapplyCursorAnimation() {
        guard let cv = resolveCaretView(),
              let layer = cv.layer else { return }
        layer.removeAllAnimations()
        layer.opacity = 1
        guard currentBlinkSpeed != .off else { return }
        let anim = CABasicAnimation(keyPath: #keyPath(CALayer.opacity))
        anim.duration = currentBlinkSpeed.duration
        anim.autoreverses = true
        anim.repeatCount = .infinity
        anim.fromValue = 1.0
        anim.toValue = 0.0
        anim.timingFunction = CAMediaTimingFunction(name: .easeIn)
        layer.add(anim, forKey: #keyPath(CALayer.opacity))
    }

    /// SwiftTerm calls `caretView.updateCursorStyle()` in `becomeFirstResponder`
    /// (line 723 in MacTerminalView.swift), which resets the animation to its
    /// default 0.7s. Re-apply on any key-window change.
    private func installFocusObserver() {
        focusObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self else { return }
                self.reapplyCursorAnimation()
                // Clear stale terminal selection when the system pasteboard changed externally
                // so returning to GhostSocket never clobbers what the user copied in another app.
                let currentChangeCount = NSPasteboard.general.changeCount
                if currentChangeCount != self.lastKnownPasteboardChangeCount {
                    self.lastKnownPasteboardChangeCount = currentChangeCount
                    if self.selectionActive {
                        self.selectNone()
                    }
                }
            }
        }
    }

    deinit {
        MainActor.assumeIsolated {
            endSessionRecording(synchronous: true)
            autoScrollTimer?.invalidate()
            trailingHighlightWorkItem?.cancel()
            removeActiveEventMonitors()
            if let o = focusObserver { NotificationCenter.default.removeObserver(o) }
        }
    }
}

/// Separate delegate so that PuttyTerminalView isn't its own processDelegate —
/// avoids infinite recursion in MacLocalTerminalView, which forwards
/// `hostCurrentDirectoryUpdate` / `processTerminated` to `processDelegate`.
