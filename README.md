# GhostSocket

[![Downloads](https://img.shields.io/github/downloads/aysman/GhostSocket-MAC/total?label=downloads&color=44cc11)](https://github.com/aysman/GhostSocket-MAC/releases)
[![Latest release](https://img.shields.io/github/v/release/aysman/GhostSocket-MAC?label=latest&color=blue)](https://github.com/aysman/GhostSocket-MAC/releases/latest)
[![Downloads of latest](https://img.shields.io/github/downloads/aysman/GhostSocket-MAC/latest/total?label=downloads%40latest&color=44cc11)](https://github.com/aysman/GhostSocket-MAC/releases/latest)
[![Stars](https://img.shields.io/github/stars/aysman/GhostSocket-MAC?label=stars&color=yellow)](https://github.com/aysman/GhostSocket-MAC/stargazers)
[![Forks](https://img.shields.io/github/forks/aysman/GhostSocket-MAC?label=forks&color=lightgrey)](https://github.com/aysman/GhostSocket-MAC/forks)
[![License](https://img.shields.io/badge/license-GPL--2.0--or--later-orange)](LICENSE)

Native macOS multi-protocol remote connection manager (**SSH, RDP, Telnet, SFTP, HTTP/HTTPS**) built in Swift & SwiftUI with direct import/export of `confCons.xml` files from **mRemoteNG**.

Designed for network engineers and system administrators who want a fast, native macOS client on Apple Silicon and Intel Macs without giving up the hierarchical connection tree, encrypted vault, and tabbed/split-panel workspace.

## Screenshots

![Main view — connection tree with an SSH tab open](examples/screenshots/screenshot-hero.png)

<details>
<summary>More screenshots</summary>

![Empty workspace placeholder when no connection is open](examples/screenshots/screenshot-main.png)

![Settings — Appearance pane (UI font size, terminal theme, row height, toggles)](examples/screenshots/screenshot-settings.png)

</details>

The sample data shown above comes from [`examples/demo-config.xml`](examples/demo-config.xml) (IANA documentation ranges only).

## Downloads

Pre-built macOS releases (`.dmg` installer and `.zip` update archives) are published on **[aysman/GhostSocket-MAC](https://github.com/aysman/GhostSocket-MAC/releases)**:

| Release | Downloads |
|---|---|
| **[Latest Release (`v2.1.11`)](https://github.com/aysman/GhostSocket-MAC/releases/latest)** | [![Latest](https://img.shields.io/github/downloads/aysman/GhostSocket-MAC/latest/total?label=latest&color=44cc11)](https://github.com/aysman/GhostSocket-MAC/releases/latest) |
| **[All Releases](https://github.com/aysman/GhostSocket-MAC/releases)** | [![Total](https://img.shields.io/github/downloads/aysman/GhostSocket-MAC/total?label=total&color=44cc11)](https://github.com/aysman/GhostSocket-MAC/releases) |

## What's New in `v2.1.11`

- **Native Terminal Search (`Cmd+F`):** Highlights render directly inside the `SwiftTerm` grid and scroll 1:1 with the buffer, with match count summary and next/previous navigation.
- **Faster SSH Startup:** Eliminated the duplicate `ssh -vv` pre-flight probe and added automatic TTL cleanup plus an LRU cap (50 entries) for the transport cache.
- **Cleaner, Thread-Safe Architecture:** Extracted `DocumentStore`, `SessionManager`, and `RDPCertificateStore`; replaced `nonisolated(unsafe)` globals with `NSLock`-protected `@Sendable` accessors; removed `Mirror` reflection on `SwiftTerm`.
- **Complete 6-Locale Coverage:** Localized `PasswordManagerView` and RDP certificate/folder-sharing security alerts across `en`, `pl`, `fr`, `pt-BR`, `ro`, and `tr`.
- **Shared Core Policies & Tests:** Moved transfer policy and folder graph validation into `MRNGCore` (14/14 unit tests passing).

## Features

- **Direct `confCons.xml` compatibility** (schemas 2.6–2.9, with mRemoteNG's default passphrase or custom master password, including whole-file encryption; saved back in the exact format expected by mRemoteNG using PBKDF2-HMAC-SHA1 + AES-256-GCM).
- **Theme-aware Network CLI Syntax Highlighting** — dynamically highlights IPv4/CIDR & IPv6 addresses, vendor interfaces (`GigabitEthernet`, `TenGigabitEthernet`, `Management`, `Port-channel`, `Vlan`, `Tunnel`, `ge-`, `xe-`, `et-`, `ae-`, `eth`, `ssl.root`, etc.), full VLAN lists/ranges, link & policy states (`up`/`down`/`err-disabled`/`permit`/`deny`), `any any` source/destination pairs, MAC addresses, full SSH/SHA-256 key fingerprints, routing/ACL/NAT keywords (`bgp`, `ospf`, `route-map`, `access-list`, `policy-map`, `object-group`, `group-policy`, `tunnel-group`, `nat`), and network protocols — automatically adapting colors to your active terminal theme without modifying device byte streams.
- **Connection tree & panels** — nested folders, attribute inheritance, drag-and-drop reordering, classic tree guide lines, active session badges, top-level panel tabs, and instant search/filter by name, host, protocol, or description.
- **SSH & Telnet** embedded in tabs via **SwiftTerm** — PuTTY-style copy-on-select, right-click paste, and SSH jump-host chaining (`ssh -J`).
- **SFTP** file transfer directly from any SSH connection context menu (*Transfer files*).
- **RDP** powered by **FreeRDP** — dynamic display resize, Retina DPI scaling, `Ctrl+Alt+Del` shortcut, bidirectional clipboard and Finder ↔ Explorer file copy, macOS keyboard layout mapping, and Remote Desktop Gateway support.
- **`.rdp` file & `rdp://` URL support** — import `.rdp` files into the tree or launch directly from Finder.
- **Embedded HTTP / HTTPS** (`WKWebView`) with automatic credential autofill for router, switch, firewall, and BMC/iLO web interfaces.
- **Encrypted Keychain Vault & Touch ID** — master password and credentials stored in macOS Keychain (`pl.aysman.GhostSocket.vault`) with optional Touch ID unlock, plus automatic timestamped XML backups (`backups/confCons-<timestamp>.xml`) on save.
- **In-app Auto-Updates** powered by **Sparkle** (*GhostSocket › Check for Updates…*).
- **External Tools** with variable macros (`%Host%`, `%Username%`, `%Port%`, `%Password%`, `%Domain%`, `%Name%`) executed in an integrated terminal tab.
- **Customizable Terminal & UI** — built-in terminal color themes, adjustable font size, `Cmd+` / `Cmd-` zoom, and live language switching (English, Polish, French, Brazilian Portuguese, Romanian, Turkish).

### Copying files between Windows RDP and macOS Finder

Files copied in Windows Explorer paste directly into Finder with `⌘V` via a macOS File Provider extension. Enable it once in:
**System Settings › General › Login Items & Extensions › File Providers › GhostSocket**.


## System requirements

- **macOS 14.0 (Sonoma)** or newer (Apple Silicon & Intel).
- Pre-built `.dmg` / Homebrew releases bundle FreeRDP, OpenSSL 3, and Sparkle — no external dependencies required.
- Building from source requires **Xcode**, **Homebrew** (`freerdp`, `openssl@3`, `xcodegen`, `dylibbundler`).

## Installation

### Option A: Homebrew Cask (recommended)

```bash
brew tap aysman/tap
brew install --cask ghostsocket
```

### Option B: Pre-built `.dmg`

Download the latest `GhostSocket-X.Y.Z.dmg` from **[Releases](https://github.com/aysman/GhostSocket-MAC/releases/latest)**, open it, and drag **GhostSocket.app** into **Applications**.

#### First launch on macOS (Gatekeeper)

Because pre-built releases are ad-hoc signed without a paid Apple Developer notarization certificate, macOS may show a Gatekeeper warning on first launch after downloading via a browser:

1. Open **GhostSocket.app** once and dismiss the Gatekeeper dialog.
2. Go to **System Settings › Privacy & Security**, scroll to **Security**, and click **Open Anyway** next to GhostSocket.
3. Confirm with Touch ID or your macOS password. Subsequent launches and in-app Sparkle updates will open without Gatekeeper prompts.

Alternatively, clear the browser quarantine attribute in Terminal:

```bash
xattr -cr /Applications/GhostSocket.app
```

### Option C: Build from source

See [BUILD.md](BUILD.md) for prerequisites, or run `./release.sh` to compile, bundle dylibs, and package a `.dmg` and `.zip`.

## License

**GPL-2.0-or-later**. See [LICENSE](LICENSE).

## Credits & dependencies

- [mRemoteNXT (v0.8)](https://github.com/cremenescu/mRemoteNXT) by Razvan Cremenescu — original open-source macOS Swift/SwiftUI codebase on which **GhostSocket** is based (GPL-2.0-or-later).
- [mRemoteNG](https://github.com/mRemoteNG/mRemoteNG) — `confCons.xml` schema compatibility and icon set (GPL-2.0).
- [FreeRDP](https://github.com/FreeRDP/FreeRDP) — RDP protocol engine (Apache-2.0).
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) — VT/xterm terminal emulator (MIT).
- [Sparkle](https://sparkle-project.org) — macOS software update framework (MIT).

## Official repositories

- Source code: **<https://github.com/aysman/GhostSocket>**
- Official binary releases & Sparkle feed: **<https://github.com/aysman/GhostSocket-MAC>**
- Homebrew Tap: **<https://github.com/aysman/homebrew-tap>**

## Author

**aysman** — <https://github.com/aysman>
