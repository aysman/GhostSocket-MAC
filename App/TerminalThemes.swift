// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit
import SwiftTerm

struct TerminalTheme {
    let background: String   // hex "RRGGBB"
    let foreground: String
    let cursor: String
    let ansi: [String]       // 16 ANSI colors
}

enum TerminalThemes {
    /// "Implicit" (Default) = SwiftTerm's stock theme; we don't override it.
    static let names = [
        "Implicit",
        "macOS Light",
        "PaperColor Light",
        "Man Page",
        "Solarized Light",
        "Solarized Dark",
        "Matrix Green",
        "Amber Phosphor",
        "Ubuntu",
        "Cobalt Blue",
        "Monokai Vivid",
        "Dracula",
        "Nord",
        "Campbell",
        "High Contrast Dark"
    ]

    static let all: [String: TerminalTheme] = [
        "macOS Light": TerminalTheme(
            background: "f2f2f2", foreground: "000000", cursor: "000000",
            ansi: ["000000", "990000", "00a600", "999900", "0000b2", "b200b2", "00a6b2", "bfbfbf",
                   "666666", "e50000", "00d900", "e5e500", "0000ff", "e500e5", "00e5e5", "e5e5e5"]),
        "PaperColor Light": TerminalTheme(
            background: "eeeeee", foreground: "444444", cursor: "d7005f",
            ansi: ["eeeeee", "af0000", "008700", "5f8700", "0087af", "878787", "005f87", "444444",
                   "bcbcbc", "d70000", "d70087", "8700af", "d75f00", "d75f00", "005faf", "005f87"]),
        "Man Page": TerminalTheme(
            background: "fef49c", foreground: "000000", cursor: "7f7f7f",
            ansi: ["000000", "cc0000", "00a600", "999900", "0000b2", "b200b2", "00a6b2", "bfbfbf",
                   "666666", "e50000", "00d900", "e5e500", "0000ff", "e500e5", "00e5e5", "e5e5e5"]),
        "Solarized Light": TerminalTheme(
            background: "fdf6e3", foreground: "657b83", cursor: "586e75",
            ansi: ["073642", "dc322f", "859900", "b58900", "268bd2", "d33682", "2aa198", "eee8d5",
                   "002b36", "cb4b16", "586e75", "657b83", "839496", "6c71c4", "93a1a1", "fdf6e3"]),
        "Solarized Dark": TerminalTheme(
            background: "002b36", foreground: "839496", cursor: "93a1a1",
            ansi: ["073642", "dc322f", "859900", "b58900", "268bd2", "d33682", "2aa198", "eee8d5",
                   "002b36", "cb4b16", "586e75", "657b83", "839496", "6c71c4", "93a1a1", "fdf6e3"]),
        "Matrix Green": TerminalTheme(
            background: "020802", foreground: "00ff41", cursor: "00ff41",
            ansi: ["001a00", "ff3333", "00cc33", "aaff00", "009944", "33ff77", "00ffcc", "99ffaa",
                   "005511", "ff6666", "33ff66", "ccff33", "00cc66", "66ff99", "33ffee", "ffffff"]),
        "Amber Phosphor": TerminalTheme(
            background: "140c00", foreground: "ffb000", cursor: "ffd000",
            ansi: ["261700", "ff4500", "cc8800", "ffaa00", "b36b00", "ff7700", "e69900", "ffd27f",
                   "664400", "ff6a33", "ffbb33", "ffdd55", "dd8800", "ff9933", "ffbb44", "fff2cc"]),
        "Ubuntu": TerminalTheme(
            background: "300a24", foreground: "ffffff", cursor: "ffffff",
            ansi: ["2e3436", "cc0000", "4e9a06", "c4a000", "3465a4", "75507b", "06989a", "d3d7cf",
                   "555753", "ef2929", "8ae234", "fce94f", "729fcf", "ad7fa8", "34e2e2", "eeeeec"]),
        "Cobalt Blue": TerminalTheme(
            background: "002240", foreground: "ffffff", cursor: "ff9d00",
            ansi: ["000000", "ff0000", "38de21", "ffe50a", "1460d2", "ff005d", "00bbbb", "bbbbbb",
                   "555555", "f40e17", "3bd01d", "edc809", "5555ff", "ff55ff", "6ae3fa", "ffffff"]),
        "Monokai Vivid": TerminalTheme(
            background: "1e1f1c", foreground: "f8f8f2", cursor: "f8f8f0",
            ansi: ["272822", "f92672", "a6e22e", "f4bf75", "66d9ef", "ae81ff", "a1efe4", "f8f8f2",
                   "75715e", "f92672", "a6e22e", "f4bf75", "66d9ef", "ae81ff", "a1efe4", "f9f8f5"]),
        "Dracula": TerminalTheme(
            background: "282a36", foreground: "f8f8f2", cursor: "f8f8f2",
            ansi: ["21222c", "ff5555", "50fa7b", "f1fa8c", "bd93f9", "ff79c6", "8be9fd", "f8f8f2",
                   "6272a4", "ff6e6e", "69ff94", "ffffa5", "d6acff", "ff92df", "a4ffff", "ffffff"]),
        "Nord": TerminalTheme(
            background: "2e3440", foreground: "d8dee9", cursor: "d8dee9",
            ansi: ["3b4252", "bf616a", "a3be8c", "ebcb8b", "81a1c1", "b48ead", "88c0d0", "e5e9f0",
                   "4c566a", "bf616a", "a3be8c", "ebcb8b", "81a1c1", "b48ead", "8fbcbb", "eceff4"]),
        "Campbell": TerminalTheme(
            background: "0c0c0c", foreground: "cccccc", cursor: "ffffff",
            ansi: ["0c0c0c", "c50f1f", "13a10e", "c19c00", "0037da", "881798", "3a96dd", "cccccc",
                   "767676", "e74856", "16c60c", "f9f1a5", "3b78ff", "b4009e", "61d6d6", "f2f2f2"]),
        "High Contrast Dark": TerminalTheme(
            background: "000000", foreground: "ffffff", cursor: "00ffff",
            ansi: ["000000", "ff3b30", "34c759", "ffcc00", "0a84ff", "bf5af2", "5ac8fa", "ffffff",
                   "8e8e93", "ff6961", "63e6be", "ffe066", "64d2ff", "da8fff", "99e9f2", "ffffff"]),
    ]

    // SwiftTerm's default ANSI palette (for restoring the "Implicit" theme).
    private static let defaultPalette = [
        "000000", "990001", "00a603", "999900", "0300b2", "b200b2", "00a5b2", "bfbfbf",
        "8a898a", "e50001", "00d800", "e5e500", "0700fe", "e500e5", "00e5e5", "e5e5e5",
    ]
    // Default colors captured once (bg/fg/cursor are not derivable from the palette).
    @MainActor private static var defaultBg: NSColor?
    @MainActor private static var defaultFg: NSColor?
    @MainActor private static var defaultCaret: NSColor?

    @MainActor
    static func apply(_ name: String, to term: LocalProcessTerminalView) {
        // Capture the default colors before any modification (once).
        if defaultBg == nil {
            defaultBg = term.nativeBackgroundColor
            defaultFg = term.nativeForegroundColor
            defaultCaret = term.caretColor
        }

        if name == "Implicit" || all[name] == nil {
            term.installColors(defaultPalette.map(swiftTermColor))
            if let bg = defaultBg { term.nativeBackgroundColor = bg }
            if let fg = defaultFg { term.nativeForegroundColor = fg }
            if let c = defaultCaret { term.caretColor = c }
            term.needsDisplay = true
            return
        }

        let theme = all[name]!
        if theme.ansi.count == 16 {
            term.installColors(theme.ansi.map(swiftTermColor))
        }
        term.nativeBackgroundColor = nsColor(theme.background)
        term.nativeForegroundColor = nsColor(theme.foreground)
        term.caretColor = nsColor(theme.cursor)
        term.needsDisplay = true
    }

    private static func bytes(_ hex: String) -> (UInt8, UInt8, UInt8) {
        var v: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&v)
        return (UInt8((v >> 16) & 0xff), UInt8((v >> 8) & 0xff), UInt8(v & 0xff))
    }

    private static func swiftTermColor(_ hex: String) -> SwiftTerm.Color {
        let (r, g, b) = bytes(hex)
        return SwiftTerm.Color(red: UInt16(r) * 257, green: UInt16(g) * 257, blue: UInt16(b) * 257)
    }

    private static func nsColor(_ hex: String) -> NSColor {
        let (r, g, b) = bytes(hex)
        return NSColor(srgbRed: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255, alpha: 1)
    }
}
