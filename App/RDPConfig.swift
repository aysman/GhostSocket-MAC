// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation
import AppKit
import Carbon

enum LegacyGraphicsHosts {
    private static let key = "legacyGraphicsHosts"

    static func contains(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        let all = UserDefaults.standard.stringArray(forKey: key) ?? []
        return all.contains(host.lowercased())
    }

    static func add(_ host: String) {
        guard !host.isEmpty else { return }
        var all = UserDefaults.standard.stringArray(forKey: key) ?? []
        let h = host.lowercased()
        guard !all.contains(h) else { return }
        all.append(h)
        UserDefaults.standard.set(all, forKey: key)
    }
}

enum CommandAsCtrl: String, CaseIterable, Identifiable {
    case both, left, right
    var id: String { rawValue }
}

// MARK: - Keyboard layout

/// The macOS input source, translated to the Windows keyboard layout id the server needs.
///
/// Only consulted when typing is sent as scancodes. A scancode says "the key in this
/// position went down"; the server resolves the position through the layout it believes the
/// session uses, so unless it is told, a Romanian Mac talking to a US-configured Windows
/// produces the US character for that position. Announcing the layout is what makes the
/// scancode path safe.
///
/// Each entry was checked against what the Mac layout actually types (base and Shift level
/// of the main block, read with UCKeyTranslate) and against the Windows layout it names. Only
/// those two levels matter: whatever a layout composes with Option goes out as a character
/// (see handleKey), so the Option level never has to agree.
///
/// `.exact` means every key of those two levels agrees. `.closest` means the letters and
/// digits agree but some punctuation does not; the session gets a notice. A layout whose
/// letters would come out wrong — QWERTY on the Mac where Windows only has QWERTZ, Colemak —
/// is left out on purpose: it falls back to characters, which are always right except in
/// console programs that read raw input.
enum KeyboardLayoutID {
    enum Match { case exact, closest }

    struct Resolution {
        /// The input source as macOS names it, for the notice.
        let name: String
        /// nil = nothing to announce; typing goes out as characters.
        let klid: UInt32?
        let match: Match?
    }

    /// Windows KLIDs: the low word is the LANGID, the high word picks a variant.
    private static let map: [String: (UInt32, Match)] = [
        // US-shaped
        "US": (0x0000_0409, .exact),
        "ABC": (0x0000_0409, .exact),
        "USExtended": (0x0000_0409, .exact),
        "Australian": (0x0000_0409, .exact),
        "Canadian": (0x0000_0409, .exact),            // en-CA types on the US layout
        "Dutch": (0x0000_0409, .exact),               // the Mac one is plain US, not Windows "Dutch"
        "Brazilian": (0x0000_0409, .exact),           // "Brazilian – Legacy": plain US
        "ABC-India": (0x0000_0409, .closest),         // ₹ where US has `
        "USInternational-PC": (0x0002_0409, .exact),
        "Brazilian-Pro": (0x0002_0409, .exact),       // "Brazilian": US with ` ' ^ ~ " as dead keys
        "Dvorak": (0x0001_0409, .exact),
        "DVORAK-QWERTYCMD": (0x0001_0409, .exact),
        "Dvorak-Left": (0x0003_0409, .exact),
        "Dvorak-Right": (0x0004_0409, .exact),
        "Maori": (0x0000_0481, .exact),
        "NewZealand": (0x0000_0481, .closest),
        "Maltese": (0x0000_043A, .closest),
        // British Isles
        "British-PC": (0x0000_0809, .exact),
        "British": (0x0000_0809, .closest),           // Mac swaps " and @
        "Irish": (0x0000_1809, .closest),
        "IrishExtended": (0x0000_1809, .closest),
        "Welsh": (0x0000_0452, .closest),
        // Canada
        "Canadian-CSA": (0x0001_1009, .exact),        // Canadian Multilingual Standard
        "CanadianFrench-PC": (0x0000_1009, .closest), // Canadian French
        // German-speaking
        "German": (0x0000_0407, .exact),
        "German-DIN-2137": (0x0000_0407, .exact),
        "ABC-QWERTZ": (0x0000_0407, .exact),
        "Austrian": (0x0000_0407, .exact),            // Austria has no layout of its own
        "SwissGerman": (0x0000_0807, .exact),
        "SwissFrench": (0x0000_100C, .exact),
        // French-speaking: the Mac AZERTY is the Belgian one, not the French PC one
        "French": (0x0000_080C, .exact),
        "French-numerical": (0x0000_080C, .exact),
        "ABC-AZERTY": (0x0000_080C, .exact),
        "Belgian": (0x0000_080C, .exact),
        "French-PC": (0x0000_040C, .exact),
        // Southern Europe
        "Italian-Pro": (0x0000_0410, .exact),         // shown as "Italian"
        "Spanish-ISO": (0x0000_040A, .exact),         // shown as "Spanish"
        "Spanish": (0x0000_040A, .closest),           // "Spanish – Legacy"
        "LatinAmerican": (0x0000_080A, .exact),
        "Portuguese": (0x0000_0816, .closest),
        "Brazilian-ABNT2": (0x0001_0416, .exact),
        // Nordic
        "Swedish": (0x0000_041D, .exact),
        "Swedish-Pro": (0x0000_041D, .exact),
        "SwedishSami-PC": (0x0000_041D, .exact),
        "Finnish": (0x0000_040B, .exact),
        "FinnishExtended": (0x0002_083B, .exact),
        "FinnishSami-PC": (0x0001_083B, .exact),
        "Danish": (0x0000_0406, .exact),
        "Norwegian": (0x0000_0414, .closest),
        "NorwegianExtended": (0x0000_0414, .closest),
        "NorwegianSami-PC": (0x0000_0414, .closest),
        "Icelandic": (0x0000_040F, .exact),
        "Faroese": (0x0000_0438, .exact),
        // Central and Eastern Europe
        "PolishPro": (0x0000_0415, .exact),           // "Polish" = Polish (Programmers)
        "Polish": (0x0001_0415, .closest),            // "Polish – QWERTZ" = Polish (214)
        "Czech": (0x0000_0405, .exact),
        "Czech-QWERTY": (0x0001_0405, .exact),
        "Slovak": (0x0000_041B, .exact),
        "Slovak-QWERTY": (0x0001_041B, .exact),
        "Hungarian": (0x0000_040E, .exact),
        "Croatian-PC": (0x0000_041A, .exact),         // "Croatian – QWERTZ"
        "Romanian-Standard": (0x0001_0418, .exact),   // ă î â ș ț on [ ] \ ; '
        "Romanian": (0x0001_0418, .closest),          // QWERTY, diacritics elsewhere
        "Albanian": (0x0000_041C, .closest),
        "Estonian": (0x0000_0425, .exact),
        "Lithuanian": (0x0001_0427, .exact),          // ą č ę ė į š ų ū on the digit row
        "Lithuanian-LST1582": (0x0002_0427, .closest),
        "Latvian": (0x0001_0426, .closest),
        // Turkish: plain "Turkish" is F – Legacy on the Mac, Turkish-Standard is F
        "Turkish-Standard": (0x0001_041F, .exact),
        "Turkish": (0x0001_041F, .closest),
        "Turkish-QWERTY-PC": (0x0000_041F, .exact),   // "Turkish Q"
        "Turkish-QWERTY": (0x0000_041F, .closest),    // "Turkish Q – Legacy"
        "Azeri": (0x0000_042C, .exact),
        // Cyrillic
        "RussianWin": (0x0000_0419, .exact),          // "Russian – PC"
        "Russian": (0x0000_0419, .closest),
        "Russian-Phonetic": (0x0002_0419, .exact),
        "Ukrainian-PC": (0x0000_0422, .exact),
        "Ukrainian": (0x0000_0422, .closest),
        "Byelorussian": (0x0000_0423, .exact),
        "Bulgarian": (0x0000_0402, .exact),
        "Bulgarian-Phonetic": (0x0004_0402, .exact),
        "Serbian": (0x0000_0C1A, .exact),
        "Macedonian": (0x0000_042F, .closest),
        "Kazakh": (0x0000_043F, .closest),
        // Other scripts
        "Greek": (0x0000_0408, .exact),
        "GreekPolytonic": (0x0006_0408, .closest),
        "Hebrew-PC": (0x0000_040D, .exact),
        "Hebrew": (0x0000_040D, .closest),
        "ArabicPC": (0x0000_0401, .closest),
        "Arabic": (0x0000_0401, .closest),
        "Persian-ISIRI2901": (0x0005_0429, .exact),
        "Persian": (0x0005_0429, .closest),
        "Georgian-QWERTY": (0x0001_0437, .exact),
        "Thai": (0x0000_041E, .exact),
        "Thai-PattaChote": (0x0001_041E, .exact),
        "Vietnamese": (0x0000_042A, .exact),
    ]

    static func current() -> Resolution {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let rawID = TISGetInputSourceProperty(source, kTISPropertyInputSourceID)
        else { return Resolution(name: "?", klid: nil, match: nil) }
        let id = Unmanaged<CFString>.fromOpaque(rawID).takeUnretainedValue() as String
        var name = id
        if let rawName = TISGetInputSourceProperty(source, kTISPropertyLocalizedName) {
            name = Unmanaged<CFString>.fromOpaque(rawName).takeUnretainedValue() as String
        }
        let prefix = "com.apple.keylayout."
        guard id.hasPrefix(prefix), let hit = map[String(id.dropFirst(prefix.count))] else {
            return Resolution(name: name, klid: nil, match: nil)
        }
        return Resolution(name: name, klid: hit.0, match: hit.1)
    }

    /// Whether the keyboard last typed on has the ISO shape (the extra key left of Z).
    /// macOS reports that key as kVK_ANSI_Grave there and the one left of 1 as
    /// kVK_ISO_Section, so the two keycodes mean different positions on ANSI and ISO.
    static var keyboardIsISO: Bool {
        KBGetLayoutType(Int16(LMGetKbdType())) == UInt32(kKeyboardISO)
    }
}
