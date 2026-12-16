// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

public enum MRemoteNGExportCredentialsOption: String, CaseIterable, Sendable {
    case keep
    case excludeUsername
    case excludePassword
    case excludeUsernameAndPassword
}

public struct MRemoteNGExportOptions: Sendable {
    public var credentialsOption: MRemoteNGExportCredentialsOption
    public var mRemoteNGCompatible: Bool

    public init(
        credentialsOption: MRemoteNGExportCredentialsOption = .keep,
        mRemoteNGCompatible: Bool = true
    ) {
        self.credentialsOption = credentialsOption
        self.mRemoteNGCompatible = mRemoteNGCompatible
    }
}

public enum MRemoteNGExporter {
    private static let standardProtocols: Set<String> = [
        "RDP", "SSH1", "SSH2", "SFTP", "Telnet", "VNC", "HTTP", "HTTPS", "Rlogin", "IntApp"
    ]

    private static let usernameKeys: [String] = [
        "Username", "RDGatewayUsername", "VNCProxyUsername", MRNGNode.oobUsernameAttribute
    ]

    private static let passwordKeys: [String] = [
        "Password", "RDGatewayPassword", "VNCProxyPassword", MRNGNode.oobPasswordAttribute
    ]

    private static let vaultReferenceKeys: [String] = [
        MRNGNode.credentialIdAttribute, MRNGNode.oobCredentialIdAttribute
    ]

    private static let ghostSocketOnlyAttributes: Set<String> = [
        MRNGNode.jumpConnectionAttribute,
        MRNGNode.sshKeyPathAttribute,
        MRNGNode.inheritSshKeyPathAttribute,
        MRNGNode.credentialIdAttribute,
        MRNGNode.inheritCredentialIdAttribute,
        MRNGNode.oobEnabledAttribute,
        MRNGNode.inheritOobAttribute,
        MRNGNode.oobCredentialIdAttribute,
        MRNGNode.oobUsernameAttribute,
        MRNGNode.oobPasswordAttribute
    ]

    /// Required attributes that mRemoteNG's C# XML deserializer reads directly via
    /// `.Attributes[name].Value` without null checks; missing keys throw NullReferenceException.
    private static let requiredMRemoteNGAttributes: [(String, String)] = [
        ("Descr", ""),
        ("Icon", "mRemoteNG"),
        ("Panel", "General"),
        ("Username", ""),
        ("Password", ""),
        ("Domain", ""),
        ("Hostname", ""),
        ("Protocol", "RDP"),
        ("Port", "3389"),
        ("ConnectToConsole", "false"),
        ("UseCredSsp", "true"),
        ("RenderingEngine", "IE"),
        ("ICAEncryptionStrength", "EncrBasic"),
        ("RDPAuthenticationLevel", "NoAuth"),
        ("LoadBalanceInfo", ""),
        ("Colors", "Colors16Bit"),
        ("Resolution", "FitToWindow"),
        ("AutomaticResize", "true"),
        ("DisplayWallpaper", "false"),
        ("DisplayThemes", "false"),
        ("EnableFontSmoothing", "false"),
        ("EnableDesktopComposition", "false"),
        ("CacheBitmaps", "false"),
        ("RedirectDiskDrives", "false"),
        ("RedirectPorts", "false"),
        ("RedirectPrinters", "false"),
        ("RedirectSmartCards", "false"),
        ("RedirectSound", "DoNotPlay"),
        ("SoundQuality", "Dynamic"),
        ("RedirectKeys", "false"),
        ("Connected", "false"),
        ("PreExtApp", ""),
        ("PostExtApp", ""),
        ("ExtApp", ""),
        ("VNCCompression", "CompNone"),
        ("VNCEncoding", "EncHextile"),
        ("VNCAuthMode", "AuthVNC"),
        ("VNCProxyType", "ProxyNone"),
        ("VNCProxyIP", ""),
        ("VNCProxyPort", "0"),
        ("VNCProxyUsername", ""),
        ("VNCProxyPassword", ""),
        ("VNCColors", "ColNormal"),
        ("VNCSmartSizeMode", "SmartSAspect"),
        ("VNCViewOnly", "false"),
        ("RDGatewayUsageMethod", "Never"),
        ("RDGatewayHostname", ""),
        ("RDGatewayUseConnectionCredentials", "Yes"),
        ("RDGatewayUsername", ""),
        ("RDGatewayPassword", ""),
        ("RDGatewayDomain", ""),
        ("InheritCacheBitmaps", "false"),
        ("InheritColors", "false"),
        ("InheritDescription", "false"),
        ("InheritDisplayThemes", "false"),
        ("InheritDisplayWallpaper", "false"),
        ("InheritEnableFontSmoothing", "false"),
        ("InheritEnableDesktopComposition", "false"),
        ("InheritDomain", "false"),
        ("InheritIcon", "false"),
        ("InheritPanel", "false"),
        ("InheritPassword", "false"),
        ("InheritPort", "false"),
        ("InheritProtocol", "false"),
        ("InheritRedirectDiskDrives", "false"),
        ("InheritRedirectKeys", "false"),
        ("InheritRedirectPorts", "false"),
        ("InheritRedirectPrinters", "false"),
        ("InheritRedirectSmartCards", "false"),
        ("InheritRedirectSound", "false"),
        ("InheritSoundQuality", "false"),
        ("InheritResolution", "false"),
        ("InheritUseConsoleSession", "false"),
        ("InheritUseCredSsp", "false"),
        ("InheritRenderingEngine", "false"),
        ("InheritICAEncryptionStrength", "false"),
        ("InheritRDPAuthenticationLevel", "false"),
        ("InheritLoadBalanceInfo", "false"),
        ("InheritPreExtApp", "false"),
        ("InheritPostExtApp", "false"),
        ("InheritExtApp", "false"),
        ("InheritVNCCompression", "false"),
        ("InheritVNCEncoding", "false"),
        ("InheritVNCAuthMode", "false"),
        ("InheritVNCProxyType", "false"),
        ("InheritVNCProxyIP", "false"),
        ("InheritVNCProxyPort", "false"),
        ("InheritVNCProxyUsername", "false"),
        ("InheritVNCProxyPassword", "false"),
        ("InheritVNCColors", "false"),
        ("InheritVNCSmartSizeMode", "false"),
        ("InheritVNCViewOnly", "false"),
        ("InheritRDGatewayUsageMethod", "false"),
        ("InheritRDGatewayHostname", "false"),
        ("InheritRDGatewayUseConnectionCredentials", "false"),
        ("InheritRDGatewayUsername", "false"),
        ("InheritRDGatewayPassword", "false"),
        ("InheritRDGatewayDomain", "false"),
        ("InheritUsername", "false"),
        ("InheritAutomaticResize", "false")
    ]

    public static func makeExportDocument(
        from source: ConfCons,
        options: MRemoteNGExportOptions
    ) -> ConfCons {
        func cloneNode(_ node: MRNGNode, parent: MRNGNode?) -> MRNGNode {
            let copy = MRNGNode(
                id: node.id,
                name: node.name,
                isContainer: node.isContainer,
                attributes: node.attributes
            )
            copy.parent = parent
            copy.pluginData = options.mRemoteNGCompatible ? nil : node.pluginData

            switch options.credentialsOption {
            case .keep:
                break
            case .excludeUsername:
                clearKeys(Self.usernameKeys, in: copy)
            case .excludePassword:
                clearKeys(Self.passwordKeys, in: copy)
            case .excludeUsernameAndPassword:
                clearKeys(Self.usernameKeys + Self.passwordKeys + Self.vaultReferenceKeys, in: copy)
            }

            if options.mRemoteNGCompatible {
                sanitizeForMRemoteNG(copy)
            }

            copy.children = node.children.map { cloneNode($0, parent: copy) }
            return copy
        }

        let clonedRoots = source.roots.map { cloneNode($0, parent: nil) }
        let targetVersion = options.mRemoteNGCompatible ? "2.6" : source.confVersion
        return ConfCons(
            encryptionEngine: source.encryptionEngine,
            blockCipherMode: source.blockCipherMode,
            kdfIterations: source.kdfIterations,
            fullFileEncryption: source.fullFileEncryption,
            protected: source.protected,
            confVersion: targetVersion,
            roots: clonedRoots
        )
    }

    private static func clearKeys(_ keys: [String], in node: MRNGNode) {
        for key in keys {
            node.attributes[key] = ""
        }
    }

    private static func sanitizeForMRemoteNG(_ node: MRNGNode) {
        for key in Self.ghostSocketOnlyAttributes {
            node.attributes.removeValue(forKey: key)
        }

        // Ensure every attribute mRemoteNG's deserializer reads unconditionally exists.
        for (key, defaultValue) in Self.requiredMRemoteNGAttributes where node.attributes[key] == nil {
            node.attributes[key] = defaultValue
        }

        if node.isContainer {
            // mRemoteNG requires Hostname="" on Container nodes; removing the attribute causes NullReferenceException.
            node.attributes["Hostname"] = ""
            node.attributes["Type"] = "Container"
            if node.attributes["Expanded"] == nil {
                node.attributes["Expanded"] = "true"
            }
        } else {
            node.attributes["Type"] = "Connection"
            if let proto = node.attributes["Protocol"],
               !proto.isEmpty,
               !Self.standardProtocols.contains(proto) {
                node.attributes["Protocol"] = "RDP"
                if (node.attributes["Port"] ?? "").isEmpty {
                    node.attributes["Port"] = "3389"
                }
            }
        }

        if let customPath = node.attributes["RedirectDiskDrivesCustom"], customPath.hasPrefix("/") {
            node.attributes["RedirectDiskDrivesCustom"] = ""
            if node.attributes["RedirectDiskDrives"] == "Custom" {
                node.attributes["RedirectDiskDrives"] = "false"
            }
        }
    }
}
