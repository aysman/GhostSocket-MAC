// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import XCTest
import MRNGCore

final class MRNGCoreTests: XCTestCase {
    func testSSHArgumentValidatorBlocksOptionInjection() {
        XCTAssertNotNil(SSHArgumentValidator.validateComponent("-oProxyCommand=id", label: "hostname"))
        XCTAssertNotNil(SSHArgumentValidator.validateComponent("host name", label: "hostname"))
        XCTAssertNotNil(SSHArgumentValidator.validateTarget(hostname: "10.0.0.1", username: "admin", jumpSpecs: ["bastion1,bastion2"]))
        XCTAssertNil(SSHArgumentValidator.validateTarget(hostname: "switch-01.corp.local", username: "netadmin", jumpSpecs: ["bastion.corp.local"]))
    }

    func testTerminalCommandBuilderBuildsExpectedSSHAndSFTPArguments() {
        let sshSpec = TerminalCommandBuilder.sshCommand(
            hostname: "10.10.1.5",
            port: 2222,
            username: "admin",
            hasPassword: true,
            jumpSpecs: ["jump1.example.com", "jump2.example.com"],
            knownHostsPath: "/tmp/known_hosts",
            transportMode: .ipQoSDisabled
        )
        XCTAssertEqual(sshSpec.executableName, "ssh")
        XCTAssertTrue(sshSpec.arguments.contains("-p"))
        XCTAssertTrue(sshSpec.arguments.contains("2222"))
        XCTAssertTrue(sshSpec.arguments.contains("IPQoS=none"))
        let proxyArg = sshSpec.arguments.first { $0.hasPrefix("ProxyCommand=") } ?? ""
        XCTAssertTrue(proxyArg.contains("jump1.example.com"))
        XCTAssertTrue(proxyArg.contains("jump2.example.com"))
        XCTAssertTrue(proxyArg.contains("UserKnownHostsFile=") && proxyArg.contains("/tmp/known_hosts"))
        XCTAssertEqual(TerminalCommandBuilder.jumpArguments(for: ["jump1.example.com", "jump2.example.com"]), ["-J", "jump1.example.com,jump2.example.com"])
        XCTAssertTrue(sshSpec.arguments.contains("PubkeyAuthentication=no"))
        XCTAssertEqual(sshSpec.arguments.suffix(2), ["--", "admin@10.10.1.5"])

        let sftpSpec = TerminalCommandBuilder.sftpCommand(
            hostname: "10.10.1.5",
            port: 22,
            username: "",
            jumpSpecs: [],
            knownHostsPath: "/tmp/known_hosts",
            transportMode: .system
        )
        XCTAssertEqual(sftpSpec.executableName, "sftp")
        XCTAssertEqual(sftpSpec.arguments.prefix(2), ["-P", "22"])
        XCTAssertFalse(sftpSpec.arguments.contains("IPQoS=none"))
        XCTAssertEqual(sftpSpec.arguments.suffix(2), ["--", "10.10.1.5"])
    }

    func testTerminalPromptDetectorClassifiesOOBAndShellPrompts() {
        XCTAssertTrue(TerminalPromptDetector.isUsernamePrompt(lastLine: "Username:", lowerLastLine: "username:"))
        XCTAssertTrue(TerminalPromptDetector.isUsernamePrompt(lastLine: "Console login:", lowerLastLine: "console login:"))
        XCTAssertFalse(TerminalPromptDetector.isUsernamePrompt(lastLine: "Password:", lowerLastLine: "password:"))

        XCTAssertTrue(TerminalPromptDetector.isPasswordPrompt(lastLine: "Password:", lowerLastLine: "password:"))
        XCTAssertTrue(TerminalPromptDetector.isPasswordPrompt(lastLine: "admin@router's password:", lowerLastLine: "admin@router's password:"))
        XCTAssertFalse(TerminalPromptDetector.isPasswordPrompt(lastLine: "Enter passphrase for key:", lowerLastLine: "enter passphrase for key:"))

        XCTAssertTrue(TerminalPromptDetector.isReturnToStartPrompt(lowerLastLine: "press return to get started"))
        XCTAssertTrue(TerminalPromptDetector.isShellPrompt(tail: "Router>", lastLine: "Router>"))
        XCTAssertTrue(TerminalPromptDetector.isAuthenticationFailure(lowerLastLine: "permission denied, please try again."))
    }

    func testCryptoRoundTripAndTildeExpansion() {
        let secret = "S3cr3t!Passw0rd"
        let master = "MasterKey#2026"
        guard let encrypted = MRNGCrypto.encrypt(plaintext: secret, password: master, iterations: 1000) else {
            XCTFail("Encryption returned nil")
            return
        }
        let decrypted = MRNGCrypto.decrypt(base64: encrypted, password: master, iterations: 1000)
        XCTAssertEqual(decrypted, secret)

        let node = MRNGNode.makeConnection(name: "TestRDP", protocolType: "RDP", hostname: "10.0.0.10")
        node.attributes["RedirectDiskDrivesCustom"] = "~/Downloads"
        let expanded = node.redirectDiskDrivesCustom
        XCTAssertFalse(expanded.hasPrefix("~"))
        XCTAssertTrue(expanded.hasSuffix("/Downloads"))
    }

    func testRDPSessionSpecResolvesDomainUserAuthAndGateway() {
        let node = MRNGNode.makeConnection(name: "CorpJump", protocolType: "RDP", hostname: "10.20.30.40")
        node.attributes["Port"] = "3390"
        node.attributes["Username"] = "CORP\\jdoe"
        node.attributes["Domain"] = ""
        node.attributes["RDPAuthenticationLevel"] = "AuthRequired"
        node.attributes["RDGatewayUsageMethod"] = "Always"
        node.attributes["RDGatewayHostname"] = "rdgw.corp.example.com:8443"
        node.attributes["RDGatewayUseConnectionCredentials"] = "No"
        node.attributes["RDGatewayUsername"] = "EXT\\gwuser"

        let spec = RDPSessionSpec.resolve(from: node, password: "HostPass!1", gatewayPassword: "GwPass!2")
        XCTAssertEqual(spec.hostname, "10.20.30.40")
        XCTAssertEqual(spec.port, 3390)
        XCTAssertEqual(spec.domain, "CORP")
        XCTAssertEqual(spec.username, "jdoe")
        XCTAssertEqual(spec.authenticationLevelCode, 2)
        XCTAssertEqual(spec.gateway?.host, "rdgw.corp.example.com")
        XCTAssertEqual(spec.gateway?.port, 8443)
        XCTAssertEqual(spec.gateway?.usageMode, 1)
        XCTAssertEqual(spec.gateway?.domain, "EXT")
        XCTAssertEqual(spec.gateway?.username, "gwuser")
        XCTAssertEqual(spec.gateway?.password, "GwPass!2")
    }


    func testConfConsParserSerializerRoundTripAndExporterSanitization() throws {
        let folder = MRNGNode.makeContainer(name: "CoreNetwork")
        let vaultID = UUID().uuidString.lowercased()
        folder.attributes[MRNGNode.credentialIdAttribute] = vaultID

        let sshNode = MRNGNode.makeConnection(name: "CoreRouter01", protocolType: "SSH2", hostname: "10.99.0.1")
        sshNode.attributes["Username"] = "netops"
        sshNode.attributes["Password"] = MRNGCrypto.encrypt(plaintext: "RouterPass!", password: MRNGCrypto.defaultPassword, iterations: 1000) ?? ""
        sshNode.attributes[MRNGNode.jumpConnectionAttribute] = "bastion-id"
        sshNode.attributes[MRNGNode.oobEnabledAttribute] = "true"
        sshNode.parent = folder
        folder.children.append(sshNode)

        let doc = ConfCons(
            encryptionEngine: "AES",
            blockCipherMode: "GCM",
            kdfIterations: 1000,
            fullFileEncryption: false,
            protected: MRNGCrypto.makeProtected(password: MRNGCrypto.defaultPassword, iterations: 1000) ?? "",
            confVersion: "2.6",
            roots: [folder]
        )

        guard let xml = ConfConsSerializer.serialize(doc) else {
            XCTFail("Serialization returned nil")
            return
        }
        let reparsed = try ConfConsParser.parse(data: Data(xml.utf8))
        XCTAssertEqual(reparsed.roots.count, 1)
        XCTAssertEqual(reparsed.roots.first?.children.first?.hostname, "10.99.0.1")

        let exportedDoc = MRemoteNGExporter.makeExportDocument(
            from: reparsed,
            options: MRemoteNGExportOptions(credentialsOption: .excludePassword, mRemoteNGCompatible: true)
        )
        let exportedConn = try XCTUnwrap(exportedDoc.roots.first?.children.first)
        XCTAssertEqual(exportedConn.attributes["Password"], "")
        XCTAssertNil(exportedConn.attributes[MRNGNode.jumpConnectionAttribute])
        XCTAssertNil(exportedConn.attributes[MRNGNode.oobEnabledAttribute])
        XCTAssertNil(exportedConn.attributes[MRNGNode.credentialIdAttribute])
    }

    func testRoyalTSImporterBlocksXXEAndImportsConnections() throws {
        let xxePayload = """
        <?xml version="1.0" encoding="utf-8"?>
        <!DOCTYPE rts [ <!ENTITY xxe SYSTEM "file:///etc/passwd"> ]>
        <RTSZDocument>
          <RoyalFolder>
            <ID>11111111-1111-1111-1111-111111111111</ID>
            <Name>&xxe;</Name>
            <ParentID>00000000-0000-0000-0000-000000000000</ParentID>
          </RoyalFolder>
          <RoyalSSHConnection>
            <ID>22222222-2222-2222-2222-222222222222</ID>
            <Name>EdgeSwitch</Name>
            <URI>10.1.2.3</URI>
            <Port>22</Port>
            <ParentID>11111111-1111-1111-1111-111111111111</ParentID>
          </RoyalSSHConnection>
        </RTSZDocument>
        """
        let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent("test-xxe-\(UUID().uuidString).rtsx")
        try Data(xxePayload.utf8).write(to: tempURL)
        defer { try? FileManager.default.removeItem(at: tempURL) }

        let result = try RoyalTSImporter.load(fileURL: tempURL)
        let folderName = result.roots.first?.name ?? ""
        XCTAssertFalse(folderName.contains("root:"), "XXE external entity must not resolve /etc/passwd")
        XCTAssertEqual(result.roots.first?.children.first?.hostname, "10.1.2.3")
    }


    func testSSHPrivateKeyInheritanceAndCommandBuilder() {
        let folder = MRNGNode.makeContainer(name: "Infra")
        folder.attributes[MRNGNode.sshKeyPathAttribute] = "~/.ssh/id_ed25519_infra"

        let conn = MRNGNode.makeConnection(name: "Edge01", protocolType: "SSH2", hostname: "10.0.1.1")
        conn.attributes[MRNGNode.inheritSshKeyPathAttribute] = "true"
        conn.parent = folder
        folder.children.append(conn)

        XCTAssertTrue(conn.sshKeyPath.hasSuffix("/.ssh/id_ed25519_infra"))
        XCTAssertFalse(conn.sshKeyPath.hasPrefix("~"))

        let spec = TerminalCommandBuilder.sshCommand(
            hostname: conn.hostname,
            port: 22,
            username: "admin",
            hasPassword: true,
            identityFile: conn.sshKeyPath,
            jumpSpecs: [],
            knownHostsPath: "/tmp/kh",
            transportMode: .system
        )
        XCTAssertTrue(spec.arguments.contains("-i"))
        XCTAssertTrue(spec.arguments.contains(conn.sshKeyPath))
        XCTAssertTrue(spec.arguments.contains("PubkeyAuthentication=yes"))
    }


    func testJumpHostProxyCommandIsolatesKnownHosts() {
        let spec = TerminalCommandBuilder.sshCommand(
            hostname: "10.20.30.40",
            port: 22,
            username: "netadmin",
            hasPassword: false,
            identityFile: nil,
            jumpSpecs: ["bastion1@192.0.2.1:2222", "bastion2@198.51.100.2"],
            knownHostsPath: "/Users/test/Library/Application Support/GhostSocket/known_hosts",
            transportMode: .system
        )
        let proxyArg = spec.arguments.first { $0.hasPrefix("ProxyCommand=") }
        XCTAssertNotNil(proxyArg)
        XCTAssertTrue(proxyArg?.contains("UserKnownHostsFile=") ?? false)
        XCTAssertTrue(proxyArg?.contains("bastion1@192.0.2.1") ?? false)
        XCTAssertTrue(proxyArg?.contains("-p 2222") ?? false)
        XCTAssertTrue(proxyArg?.contains("bastion2@198.51.100.2") ?? false)
    }


    func testMacroExpanderQuotesShellArgumentsBlocksPasswordAndSanitizesEnv() {
        let node = MRNGNode.makeConnection(name: "Core; rm -rf /", protocolType: "SSH2", hostname: "10.0.0.1")
        node.attributes["Username"] = "ops$admin"
        node.attributes["Port"] = "2222"

        let expanded = MacroExpander.substituteMacros("ping -p %PORT% %host% \"%Username%\" '%Name%'", node: node)
        XCTAssertEqual(expanded, "ping -p '2222' '10.0.0.1' \"ops\\$admin\" 'Core; rm -rf /'")

        XCTAssertTrue(MacroExpander.containsPasswordMacro("echo %Password%"))
        XCTAssertTrue(MacroExpander.containsPasswordMacro("echo %password%"))
        XCTAssertTrue(MacroExpander.containsPasswordMacro("echo %PASSWORD%"))
        XCTAssertFalse(MacroExpander.containsPasswordMacro("echo %Username%"))

        let cleanEnv = MacroExpander.sanitizedEnvironment(from: [
            "PATH": "/usr/bin:/bin",
            "HOME": "/Users/test",
            "LC_ALL": "en_US.UTF-8",
            "GITHUB_TOKEN": "ghp_secret",
            "AWS_SECRET_ACCESS_KEY": "secret",
            "CUSTOM_API_KEY": "12345"
        ])
        XCTAssertEqual(cleanEnv["PATH"], "/usr/bin:/bin")
        XCTAssertEqual(cleanEnv["LC_ALL"], "en_US.UTF-8")
        XCTAssertNil(cleanEnv["GITHUB_TOKEN"])
        XCTAssertNil(cleanEnv["AWS_SECRET_ACCESS_KEY"])
        XCTAssertNil(cleanEnv["CUSTOM_API_KEY"])
    }


    func testExporterStripsOOBCredentialsAndVaultIDsWhenExcludingCredentials() {
        let node = MRNGNode.makeConnection(name: "Switch-Core", protocolType: "SSH2", hostname: "10.1.1.1")
        node.attributes["Username"] = "netadmin"
        node.attributes["Password"] = "enc-pass"
        node.attributes[MRNGNode.oobUsernameAttribute] = "console-user"
        node.attributes[MRNGNode.oobPasswordAttribute] = "enc-oob-pass"
        node.attributes[MRNGNode.credentialIdAttribute] = UUID().uuidString
        node.attributes[MRNGNode.oobCredentialIdAttribute] = UUID().uuidString

        let doc = ConfCons(
            encryptionEngine: "AES",
            blockCipherMode: "GCM",
            kdfIterations: 1000,
            fullFileEncryption: false,
            protected: "",
            confVersion: "2.6",
            roots: [node]
        )

        let exported = MRemoteNGExporter.makeExportDocument(
            from: doc,
            options: MRemoteNGExportOptions(credentialsOption: .excludeUsernameAndPassword, mRemoteNGCompatible: false)
        )
        let exportedNode = exported.roots[0]
        XCTAssertEqual(exportedNode.attributes["Username"], "")
        XCTAssertEqual(exportedNode.attributes["Password"], "")
        XCTAssertEqual(exportedNode.attributes[MRNGNode.oobUsernameAttribute], "")
        XCTAssertEqual(exportedNode.attributes[MRNGNode.oobPasswordAttribute], "")
        XCTAssertEqual(exportedNode.attributes[MRNGNode.credentialIdAttribute], "")
        XCTAssertEqual(exportedNode.attributes[MRNGNode.oobCredentialIdAttribute], "")
    }

    func testRDPFileParsingEncodingsURIAndMapping() {
        let rdpText = """
        full address:s:[::1]:3390
        username:s:CORP\\jdoe
        gatewayhostname:s:gw.example.com
        gatewayusagemethod:i:1
        gatewaycredentialssource:i:0
        redirectprinters:i:1
        audiomode:i:0
        session bpp:i:32
        authentication level:i:1
        enablecredsspsupport:i:0
        screen mode id:i:2
        password 51:b:01000000
        """
        let settings = RDPFile.parse(text: rdpText)
        XCTAssertTrue(RDPFile.hadPassword(settings))
        let addr = RDPFile.address(settings)
        XCTAssertEqual(addr?.host, "::1")
        XCTAssertEqual(addr?.port, 3390)

        let node = RDPFile.makeConnection(name: "IPv6Host", settings: settings)
        XCTAssertEqual(node?.hostname, "::1")
        XCTAssertEqual(node?.attributes["Port"], "3390")
        XCTAssertEqual(node?.attributes["Domain"], "CORP")
        XCTAssertEqual(node?.attributes["Username"], "jdoe")
        XCTAssertEqual(node?.attributes["RDGatewayHostname"], "gw.example.com")
        XCTAssertEqual(node?.attributes["RDGatewayUsageMethod"], "Always")
        XCTAssertEqual(node?.attributes["RedirectPrinters"], "true")
        XCTAssertEqual(node?.attributes["RedirectSound"], "BringToThisComputer")
        XCTAssertEqual(node?.attributes["Colors"], "Colors32Bit")
        XCTAssertEqual(node?.attributes["RDPAuthenticationLevel"], "AuthRequired")
        XCTAssertEqual(node?.attributes["UseCredSsp"], "false")
        XCTAssertEqual(node?.attributes["Resolution"], "Fullscreen")

        // UTF-16LE with BOM
        var utf16Data = Data([0xFF, 0xFE])
        utf16Data.append(rdpText.data(using: .utf16LittleEndian)!)
        let parsedUTF16 = RDPFile.parse(data: utf16Data)
        XCTAssertEqual(parsedUTF16["full address"], "[::1]:3390")

        // rdp:// URI scheme
        let uriSettings = RDPFile.parse(uri: "rdp://full%20address=s:rdp.example.com:3391&username=s:admin")
        XCTAssertEqual(RDPFile.address(uriSettings ?? [:])?.host, "rdp.example.com")
        XCTAssertEqual(RDPFile.address(uriSettings ?? [:])?.port, 3391)
        XCTAssertNil(RDPFile.parse(uri: "https://example.com"))
    }

    func testDirectTransferPolicyValidatesSelectionLimitsAndSpecialFiles() throws {
        let policy = GhostSocketDirectTransferPolicy()

        // Empty selection
        let emptyResult = policy.validate(paths: [])
        XCTAssertFalse(emptyResult.isAllowed)
        XCTAssertTrue(emptyResult.violations.contains { $0.kind == .emptySelection })

        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("gs-policy-test-\(UUID().uuidString)")
        try fm.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempDir) }

        // Missing file
        let missingPath = tempDir.appendingPathComponent("missing.txt").path
        let missingResult = policy.validate(paths: [missingPath])
        XCTAssertFalse(missingResult.isAllowed)
        XCTAssertTrue(missingResult.violations.contains { $0.kind == .fileMissing })

        // Directory rejected
        let dirResult = policy.validate(paths: [tempDir.path])
        XCTAssertFalse(dirResult.isAllowed)
        XCTAssertTrue(dirResult.violations.contains { $0.kind == .notARegularFile })

        // Valid regular file
        let fileURL = tempDir.appendingPathComponent("sample.txt")
        try Data("hello world".utf8).write(to: fileURL)
        let validResult = policy.validate(paths: [fileURL.path])
        XCTAssertTrue(validResult.isAllowed)
        XCTAssertEqual(validResult.fileCount, 1)
        XCTAssertEqual(validResult.totalBytes, 11)

        // Symlink rejected
        let linkURL = tempDir.appendingPathComponent("link.txt")
        try fm.createSymbolicLink(at: linkURL, withDestinationURL: fileURL)
        let linkResult = policy.validate(paths: [linkURL.path])
        XCTAssertFalse(linkResult.isAllowed)
        XCTAssertTrue(linkResult.violations.contains { $0.kind == .symbolicLinkNotAllowed })

        // Too many files
        var manyPaths: [String] = []
        for i in 0..<(GhostSocketTransferLimits.maximumFileCount + 1) {
            let u = tempDir.appendingPathComponent("f\(i).txt")
            try Data("x".utf8).write(to: u)
            manyPaths.append(u.path)
        }
        let tooManyResult = policy.validate(paths: manyPaths)
        XCTAssertFalse(tooManyResult.isAllowed)
        XCTAssertTrue(tooManyResult.violations.contains { $0.kind == .tooManyFiles })

        // Byte formatting
        XCTAssertEqual(GhostSocketDirectTransferPolicy.formatBytes(1024 * 1024), "1.00 MiB")
        XCTAssertEqual(GhostSocketDirectTransferPolicy.formatBytes(2 * 1024 * 1024 * 1024), "2.00 GiB")
    }

    func testFolderGraphValidatorDetectsErrorsAndAcceptsValidTree() {
        let rootId = UUID()
        let childId = UUID()
        let leafId = UUID()

        let validTree = [
            GhostSocketFolderNode(id: rootId, parentId: nil, name: "Root"),
            GhostSocketFolderNode(id: childId, parentId: rootId, name: "Child"),
            GhostSocketFolderNode(id: leafId, parentId: childId, name: "Leaf")
        ]
        XCTAssertNoThrow(try GhostSocketFolderGraphValidator.validate(validTree))

        // Duplicate ID
        let duplicate = [
            GhostSocketFolderNode(id: rootId, parentId: nil, name: "A"),
            GhostSocketFolderNode(id: rootId, parentId: nil, name: "B")
        ]
        XCTAssertThrowsError(try GhostSocketFolderGraphValidator.validate(duplicate)) { err in
            XCTAssertEqual(err as? GhostSocketFolderGraphError, .duplicateId(rootId))
        }

        // Self-parent
        let selfParent = [
            GhostSocketFolderNode(id: rootId, parentId: rootId, name: "Self")
        ]
        XCTAssertThrowsError(try GhostSocketFolderGraphValidator.validate(selfParent)) { err in
            if case .selfParent = err as? GhostSocketFolderGraphError { } else {
                XCTFail("Expected selfParent error, got \(err)")
            }
        }

        // Missing parent
        let orphanId = UUID()
        let missingParent = [
            GhostSocketFolderNode(id: childId, parentId: orphanId, name: "Orphan")
        ]
        XCTAssertThrowsError(try GhostSocketFolderGraphValidator.validate(missingParent)) { err in
            if case .missingParent(_, let parentId) = err as? GhostSocketFolderGraphError {
                XCTAssertEqual(parentId, orphanId)
            } else {
                XCTFail("Expected missingParent error, got \(err)")
            }
        }

        // Cycle A -> B -> A
        let cycle = [
            GhostSocketFolderNode(id: rootId, parentId: childId, name: "A"),
            GhostSocketFolderNode(id: childId, parentId: rootId, name: "B")
        ]
        XCTAssertThrowsError(try GhostSocketFolderGraphValidator.validate(cycle)) { err in
            if case .cycleDetected = err as? GhostSocketFolderGraphError { } else {
                XCTFail("Expected cycleDetected error, got \(err)")
            }
        }
    }
}
