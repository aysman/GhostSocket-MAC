// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit
import CoreGraphics
import MRNGCore

extension RDPNSView {
    // MARK: - RDPClientDelegate

    func rdpClient(_ client: RDPClient, didConnectWithWidth width: Int32, height: Int32) {
        desktop = CGSize(width: Int(width), height: Int(height))
        didConnectOnce = true
        connectedAt = Date()
    }

    func rdpClient(_ client: RDPClient, didUpdate image: CGImage) {
        clearStatus()
        layer?.contents = image
        framesShown &+= 1
        if let notice = keyboardNotice {
            keyboardNotice = nil
            showNotice(notice)
        }
    }

    func rdpClient(_ client: RDPClient, didUpdateCursor image: CGImage, hotSpot: CGPoint) {
        // The image is in remote pixels, which are backing pixels here (the desktop is
        // requested at the tab's pixel size), so points = pixels / backing scale. Without
        // dividing, every cursor would be drawn at twice its size on a Retina display.
        let scale = window?.backingScaleFactor ?? 2.0
        let size = NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        guard size.width > 0, size.height > 0 else { return }
        let nsImage = NSImage(cgImage: image, size: size)
        let hot = NSPoint(x: hotSpot.x / scale, y: hotSpot.y / scale)
        applyCursor(NSCursor(image: nsImage, hotSpot: hot))
    }

    func rdpClientDidHideCursor(_ client: RDPClient) {
        // A fully transparent cursor rather than NSCursor.hide(), which is a global
        // counter: one unbalanced call and the pointer stays gone across the whole app.
        let blank = NSImage(size: NSSize(width: 1, height: 1))
        blank.lockFocus()
        NSColor.clear.set()
        NSBezierPath.fill(NSRect(x: 0, y: 0, width: 1, height: 1))
        blank.unlockFocus()
        applyCursor(NSCursor(image: blank, hotSpot: .zero))
    }

    func rdpClientDidResetCursor(_ client: RDPClient) {
        applyCursor(nil)
    }

    /// A notice or terms of use from the RD Gateway, as a sheet on this window. The tab
    /// may not be the one on screen, so the title names the connection.
    func rdpClient(_ client: RDPClient, gatewayMessage message: String,
                   consentRequired: Bool, reply: @escaping (Bool) -> Void) {
        let alert = NSAlert()
        alert.messageText = String(format: t("Gateway.MessageTitle"), session.node.name)
        alert.informativeText = message
        if consentRequired {
            alert.addButton(withTitle: t("Gateway.Accept"))
            alert.addButton(withTitle: t("Gateway.Decline"))
        } else {
            alert.addButton(withTitle: t("Gateway.OK"))
        }
        guard let window else {
            reply(alert.runModal() == .alertFirstButtonReturn)
            return
        }
        alert.beginSheetModal(for: window) { reply($0 == .alertFirstButtonReturn) }
    }

    /// Verifies the remote RDP server TLS certificate using TOFU or explicit user consent.
    func rdpClient(_ client: RDPClient,
                   verifyCertificateForHost host: String,
                   port: Int32,
                   commonName: String,
                   subject: String,
                   issuer: String,
                   fingerprint: String,
                   isChanged: Bool,
                   oldFingerprint: String,
                   reply: @escaping (Bool) -> Void) {
        let targetHost = host.isEmpty ? session.node.hostname : host
        let targetPort = port > 0 ? Int(port) : session.node.port
        let savedFingerprint = TrustedRDPCertificates.fingerprint(forHost: targetHost, port: targetPort)
        let mismatch = isChanged || (savedFingerprint != nil && savedFingerprint != fingerprint)
        let level = session.node.rdpAuthenticationLevel

        // Known matching fingerprint in TOFU or Warn mode: allow silently.
        if !mismatch, let saved = savedFingerprint, saved == fingerprint {
            reply(true)
            return
        }

        // First time seeing this host in TOFU (NoAuth) mode: pin and trust automatically.
        if !mismatch, savedFingerprint == nil, level == "NoAuth" {
            TrustedRDPCertificates.save(fingerprint: fingerprint, forHost: targetHost, port: targetPort)
            reply(true)
            return
        }

        let alert = NSAlert()
        if mismatch {
            alert.alertStyle = .critical
            alert.messageText = String(format: t("RDP.CertChanged.Title"), targetHost, targetPort)
            let previous = savedFingerprint ?? (oldFingerprint.isEmpty ? "(unknown)" : oldFingerprint)
            alert.informativeText = "WARNING: The remote certificate fingerprint has changed. This could indicate a Man-in-the-Middle attack or a regenerated server certificate.\n\n"
                + "Subject: \(subject.isEmpty ? commonName : subject)\n"
                + "Issuer: \(issuer)\n\n"
                + "Previous SHA-256:\n\(previous)\n\n"
                + "New SHA-256:\n\(fingerprint)"
            alert.addButton(withTitle: t("RDP.CertChanged.Abort"))
            alert.addButton(withTitle: t("RDP.CertChanged.TrustNew"))
            let handleResponse: (NSApplication.ModalResponse) -> Void = { resp in
                let accepted = (resp == .alertSecondButtonReturn)
                if accepted {
                    TrustedRDPCertificates.save(fingerprint: fingerprint, forHost: targetHost, port: targetPort)
                }
                reply(accepted)
            }
            if let window {
                alert.beginSheetModal(for: window, completionHandler: handleResponse)
            } else {
                handleResponse(alert.runModal())
            }
        } else {
            alert.alertStyle = .warning
            alert.messageText = String(format: t("RDP.CertUntrusted.Title"), targetHost, targetPort)
            alert.informativeText = "The server presented a certificate that is not trusted by the system root store.\n\n"
                + "Subject: \(subject.isEmpty ? commonName : subject)\n"
                + "Issuer: \(issuer)\n\n"
                + "SHA-256 Fingerprint:\n\(fingerprint)"
            alert.addButton(withTitle: t("RDP.CertUntrusted.Trust"))
            alert.addButton(withTitle: t("RDP.CertUntrusted.Cancel"))
            let handleResponse: (NSApplication.ModalResponse) -> Void = { resp in
                let accepted = (resp == .alertFirstButtonReturn)
                if accepted {
                    TrustedRDPCertificates.save(fingerprint: fingerprint, forHost: targetHost, port: targetPort)
                }
                reply(accepted)
            }
            if let window {
                alert.beginSheetModal(for: window, completionHandler: handleResponse)
            } else {
                handleResponse(alert.runModal())
            }
        }
    }

    /// Approved custom RedirectDiskDrivesCustom paths per host so foreign confCons.xml files
    /// cannot silently expose sensitive local directories (such as ~/.ssh or /) without consent.
    private static let approvedCustomSharesLegacyKey = "approvedRDPSharedFolders"
    private static let approvedCustomSharesService = "pl.aysman.GhostSocket.rdp-shares"
    private static let approvedCustomSharesAccount = "approved-custom-shares-v1"

    private static func loadApprovedCustomShares() -> [String] {
        if let legacy = UserDefaults.standard.stringArray(forKey: approvedCustomSharesLegacyKey), !legacy.isEmpty {
            saveApprovedCustomShares(legacy)
            UserDefaults.standard.removeObject(forKey: approvedCustomSharesLegacyKey)
            return legacy
        }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: approvedCustomSharesService,
            kSecAttrAccount as String: approvedCustomSharesAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data,
              let list = try? JSONDecoder().decode([String].self, from: data) else {
            return []
        }
        return list
    }

    private static func saveApprovedCustomShares(_ list: [String]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: approvedCustomSharesService,
            kSecAttrAccount as String: approvedCustomSharesAccount
        ]
        let attrs: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        if SecItemUpdate(query as CFDictionary, attrs as CFDictionary) == errSecItemNotFound {
            var add = query
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    func isCustomShareApproved(path: String, host: String) -> Bool {
        let entryKey = "\(host.lowercased())|\(path)"
        let approved = Self.loadApprovedCustomShares()
        if approved.contains(entryKey) {
            return true
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("RDP.Share.Title")
        alert.informativeText = String(format: t("RDP.Share.Body"), host, path)
        alert.addButton(withTitle: t("RDP.Share.Allow"))
        alert.addButton(withTitle: t("RDP.Share.Block"))
        let allowed = (alert.runModal() == .alertFirstButtonReturn)
        if allowed {
            var updated = approved
            updated.append(entryKey)
            Self.saveApprovedCustomShares(updated)
        }
        return allowed
    }

    /// Returns the canonical, verified macOS directory redirected into this RDP session (if enabled), or nil.
    func effectiveSharedFolder(for node: MRNGNode) -> String? {
        guard node.redirectDiskDrives else { return nil }
        let candidate: String
        let isCustomFromConfig: Bool
        let own = node.redirectDiskDrivesCustom
        if !own.isEmpty {
            candidate = own
            isCustomFromConfig = true
        } else {
            let fallback = (UserDefaults.standard.string(forKey: "sharedFolderPath") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard MRNGNode.isValidPosixSharedFolderPath(fallback) else { return nil }
            candidate = (fallback as NSString).expandingTildeInPath
            isCustomFromConfig = false
        }
        let resolvedURL = URL(fileURLWithPath: candidate).resolvingSymlinksInPath().standardizedFileURL
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolvedURL.path, isDirectory: &isDir), isDir.boolValue else {
            return nil
        }
        if isCustomFromConfig {
            let globalPref = (UserDefaults.standard.string(forKey: "sharedFolderPath") ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let globalResolved = globalPref.isEmpty
                ? ""
                : URL(fileURLWithPath: (globalPref as NSString).expandingTildeInPath).resolvingSymlinksInPath().standardizedFileURL.path
            if resolvedURL.path != globalResolved && !isCustomShareApproved(path: resolvedURL.path, host: node.hostname) {
                return nil
            }
        }
        return resolvedURL.path
    }

    /// Validates direct clipboard file transfer (Mac → RDP) against `GhostSocketDirectTransferPolicy`
    /// and guides the user to the redirected shared folder when limits or file types are violated.
    func rdpClient(_ client: RDPClient, validateLocalClipboardFiles urls: [URL]) -> [URL] {
        let result = sessionBridge.validateDirectTransfer(urls: urls)
        if result.isAllowed {
            return result.files.map { URL(fileURLWithPath: $0.path) }
        }
        showDirectTransferBlockedAlert(result: result)
        return []
    }

    func showDirectTransferBlockedAlert(result: GhostSocketTransferValidationResult) {
        guard !transferPolicyAlertVisible else { return }
        transferPolicyAlertVisible = true

        let reasons = result.violations.map { "• \($0.message)" }.joined(separator: "\n")
        let maxFile = GhostSocketDirectTransferPolicy.formatBytes(GhostSocketTransferLimits.maximumFileBytes)
        let maxQueue = GhostSocketDirectTransferPolicy.formatBytes(GhostSocketTransferLimits.maximumQueueBytes)
        let maxCount = GhostSocketTransferLimits.maximumFileCount

        let guidance: String
        if let folder = effectiveSharedFolder(for: session.node) {
            let shown = (folder as NSString).abbreviatingWithTildeInPath
            guidance = String(format: t("DirectTransfer.Blocked.SharedActive"), shown)
        } else {
            guidance = t("DirectTransfer.Blocked.SharedInactive")
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = t("DirectTransfer.Blocked.Title")
        alert.informativeText = String(format: t("DirectTransfer.Blocked.Body"),
                                       reasons, maxFile, maxCount, maxQueue, guidance)
        alert.addButton(withTitle: t("DirectTransfer.Blocked.OK"))

        if let window {
            alert.beginSheetModal(for: window) { [weak self] _ in
                self?.transferPolicyAlertVisible = false
            }
        } else {
            alert.runModal()
            transferPolicyAlertVisible = false
        }
    }

    /// Explorer copied files: offer them to the Finder. Nothing is transferred until a paste.
    func rdpClient(_ client: RDPClient, didCopy files: [RDPRemoteFile]) {
        RemoteClipboardServer.shared.offer(files, from: client)
    }

    func rdpClientNeedsLegacyGraphics(_ client: RDPClient) {
        let host = session.node.hostname
        guard !LegacyGraphicsHosts.contains(host) else { return }
        LegacyGraphicsHosts.add(host)
        // The pipeline was advertised before the server identified itself, so this
        // connection can't be salvaged — reconnect, which now starts on the legacy path.
        showStatus(t("Status.ReconnectingLegacyGraphics"))
        onNeedsReconnect?()
    }

    func rdpClient(_ client: RDPClient, isReconnectingAttempt attempt: Int32) {
        let host = session.node.hostname
        showStatus(attempt == 0 ? String(format: t("RDP.Reconnecting"), host)
                                : String(format: t("RDP.ReconnectingAttempt"), host, Int(attempt), 10))
    }

    func rdpClient(_ client: RDPClient, didDisconnectWithError error: String?, reason: String?) {
        RemoteClipboardServer.shared.sessionClosed(client)
        // The explanation first; FreeRDP's own wording, which names the exact code, under it.
        if let reason {
            showStatus(t(reason) + (error.map { "\n" + $0 } ?? ""))
        } else {
            showStatus(error ?? t("RDP.Disconnected"))
        }
        onEnded?()
        if didConnectOnce { onDisconnect?() }
    }
}
