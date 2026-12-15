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
        XCTAssertTrue(sshSpec.arguments.contains("-J"))
        XCTAssertTrue(sshSpec.arguments.contains("jump1.example.com,jump2.example.com"))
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
}
