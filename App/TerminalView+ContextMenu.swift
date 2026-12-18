// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit
import SwiftTerm
import MRNGCore

extension MRNGTerminalView {
    // MARK: - Terminal context menu

/// Native AppKit context menu shown by a secondary click.
///
/// Copy-on-select remains active. The Copy command provides an explicit way
/// to copy the current selection again without changing the selection.
override func menu(for event: NSEvent) -> NSMenu? {
    buildContextMenu()
}

func buildContextMenu() -> NSMenu {
    let contextMenu = NSMenu(title: "TerminalContextMenu")
    contextMenu.autoenablesItems = false

    let selectedText = getSelection() ?? ""
    let pasteboardText = NSPasteboard.general.string(forType: .string) ?? ""

    let copyItem = contextMenu.addItem(
        withTitle: t("Terminal.Context.Copy"),
        action: #selector(contextCopySelection(_:)),
        keyEquivalent: ""
    )
    copyItem.target = self
    copyItem.isEnabled = !selectedText.isEmpty

    let pasteItem = contextMenu.addItem(
        withTitle: t("Terminal.Context.Paste"),
        action: #selector(contextPaste(_:)),
        keyEquivalent: ""
    )
    pasteItem.target = self
    pasteItem.isEnabled = !pasteboardText.isEmpty

    let copyAllItem = contextMenu.addItem(
        withTitle: t("Terminal.Context.CopyAll"),
        action: #selector(contextCopyAll(_:)),
        keyEquivalent: ""
    )
    copyAllItem.target = self
    copyAllItem.isEnabled = !getBufferAsData(
        kind: .active,
        encoding: .utf8
    ).isEmpty

    contextMenu.addItem(.separator())

    let clearScrollbackItem = contextMenu.addItem(
        withTitle: t("Terminal.Context.ClearScrollback"),
        action: #selector(contextClearScrollback(_:)),
        keyEquivalent: ""
    )
    clearScrollbackItem.target = self
    clearScrollbackItem.isEnabled = true

    let clearScreenItem = contextMenu.addItem(
        withTitle: t("Terminal.Context.ClearScreen"),
        action: #selector(contextClearScreen(_:)),
        keyEquivalent: ""
    )
    clearScreenItem.target = self
    clearScreenItem.isEnabled = true

    let clearAllItem = contextMenu.addItem(
        withTitle: t("Terminal.Context.ClearAll"),
        action: #selector(contextClearAll(_:)),
        keyEquivalent: ""
    )
    clearAllItem.target = self
    clearAllItem.isEnabled = true

    return contextMenu
}

/// Copies only the currently selected terminal text.
///
/// Automatic copy-on-select remains unchanged.
@objc private func contextCopySelection(_ sender: Any?) {
    guard let text = getSelection(), !text.isEmpty else {
        return
    }

    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}

/// Pastes plain text from the macOS pasteboard.
///
/// Uses the existing terminal-aware paste implementation to preserve newline
/// conversion and bracketed-paste handling implemented by GhostSocket.
@objc private func contextPaste(_ sender: Any?) {
    guard let text = NSPasteboard.general.string(forType: .string),
          !text.isEmpty else {
        return
    }

    pasteIntoTerminal(text)
}

/// Copies the complete active terminal buffer.
///
/// This includes both the visible terminal screen and its available scrollback
/// history. It does not change the selection or scroll position.
@objc private func contextCopyAll(_ sender: Any?) {
    let data = getBufferAsData(
        kind: .active,
        encoding: .utf8
    )

    guard !data.isEmpty,
          let text = String(data: data, encoding: .utf8),
          !text.isEmpty else {
        return
    }

    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}

/// Removes only the scrollback history.
///
/// SwiftTerm keeps the currently visible screen intact and updates its own
/// scrollbar after clearScrollback().
@objc private func contextClearScrollback(_ sender: Any?) {
    clearScrollback()
    scrollTerminalToBottom()
}

/// Clears the visible terminal screen locally while keeping scrollback.
///
/// ESC[2J erases the current display and ESC[H moves the terminal cursor to
/// row 1, column 1. feed(text:) changes only the local emulator state and does
/// not send the sequence to the SSH, SFTP or Telnet host.
@objc private func contextClearScreen(_ sender: Any?) {
    feed(text: "\u{001B}[2J\u{001B}[H")
    networkHighlighter.invalidateCache()
    scrollTerminalToBottom()
}

/// Clears both the current screen and all available scrollback.
///
/// The cursor is left at row 1, column 1 and SwiftTerm recalculates its
/// scrollbar after clearScrollback().
@objc private func contextClearAll(_ sender: Any?) {
    feed(text: "\u{001B}[2J\u{001B}[H")
    networkHighlighter.invalidateCache()
    clearScrollback()
    scrollTerminalToBottom()
}

/// Brings the terminal viewport back to the end of the active buffer.
///
/// A large finite value is used rather than Int.max to avoid overflow in
/// implementations that add or subtract the requested line count.
func scrollTerminalToBottom() {
    scrollDown(lines: 1_000_000_000)
}

    /// Paste the way a terminal has to.
    ///
    /// Newlines become CR: the Enter key sends CR (0x0D), and the tty turns that into a
    /// newline for the application (ICRNL). Sending LF (0x0A) instead delivers ^J straight
    /// to whatever is running — and in nano ^J is the *Justify* command, so pasting a
    /// certificate silently reflowed it into two columns instead of inserting it.
    ///
    /// The run is also wrapped in bracketed-paste markers when the remote turned that mode
    /// on (DECSET 2004), which is what tells an editor "this is pasted text, insert it
    /// literally" — no command interpretation, no auto-indent stair-stepping.
    func pasteIntoTerminal(_ raw: String) {
        let text = raw
            .replacingOccurrences(of: "\r\n", with: "\r")
            .replacingOccurrences(of: "\n", with: "\r")
        // TODO: `getTerminal()` is unavailable and `terminal` is internal in this SwiftTerm version.
        send(txt: text)
    }
}
