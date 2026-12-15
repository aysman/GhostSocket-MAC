// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// Resolved RD Gateway parameters derived from an `MRNGNode`.
public struct RDGatewaySpec: Sendable, Equatable {
    public let host: String
    public let port: Int
    public let usageMode: Int32
    public let sameCredentials: Bool
    public let username: String
    public let domain: String
    public let password: String

    public init(
        host: String,
        port: Int,
        usageMode: Int32,
        sameCredentials: Bool,
        username: String,
        domain: String,
        password: String
    ) {
        self.host = host
        self.port = port
        self.usageMode = usageMode
        self.sameCredentials = sameCredentials
        self.username = username
        self.domain = domain
        self.password = password
    }
}

/// Cross-platform resolved configuration for launching an RDP client session.
public struct RDPSessionSpec: Sendable, Equatable {
    public let hostname: String
    public let port: Int
    public let username: String
    public let domain: String
    public let password: String
    public let authenticationLevelCode: Int32
    public let gateway: RDGatewaySpec?

    public init(
        hostname: String,
        port: Int,
        username: String,
        domain: String,
        password: String,
        authenticationLevelCode: Int32,
        gateway: RDGatewaySpec?
    ) {
        self.hostname = hostname
        self.port = port
        self.username = username
        self.domain = domain
        self.password = password
        self.authenticationLevelCode = authenticationLevelCode
        self.gateway = gateway
    }

    /// Splits a `DOMAIN\user` value into `(domain, username)` when `domain` is empty.
    public static func splitDomainUser(username rawUser: String, domain rawDomain: String) -> (domain: String, username: String) {
        var user = rawUser
        var domain = rawDomain
        if domain.isEmpty, let separator = user.range(of: "\\") {
            domain = String(user[..<separator.lowerBound])
            user = String(user[separator.upperBound...])
        }
        return (domain, user)
    }

    /// Maps mRemoteNG `RDPAuthenticationLevel` strings to FreeRDP authentication level codes.
    public static func authenticationLevelCode(for level: String) -> Int32 {
        switch level {
        case "AuthRequired": return 2
        case "WarnOnAuthFailure": return 1
        default: return 0
        }
    }

    /// Resolves credentials, authentication mode, and optional RD Gateway settings from a node.
    public static func resolve(
        from node: MRNGNode,
        password: String,
        gatewayPassword: String
    ) -> RDPSessionSpec {
        let split = splitDomainUser(username: node.username, domain: node.domain)
        let authCode = authenticationLevelCode(for: node.rdpAuthenticationLevel)

        let gatewaySpec: RDGatewaySpec?
        let usage = node.gatewayUsageMethod
        if (usage == "Always" || usage == "Detect"), !node.gatewayHostname.isEmpty {
            let (gwHost, gwPort) = RDPFile.splitHostPort(node.gatewayHostname, defaultPort: 443)
            let same = node.gatewayUseConnectionCredentials == "Yes"
            let rawGwUser = same ? split.username : node.gatewayUsername
            let rawGwDomain = same ? split.domain : node.gatewayDomain
            let gwSplit = splitDomainUser(username: rawGwUser, domain: rawGwDomain)
            gatewaySpec = RDGatewaySpec(
                host: gwHost,
                port: gwPort,
                usageMode: usage == "Detect" ? 2 : 1,
                sameCredentials: same,
                username: gwSplit.username,
                domain: gwSplit.domain,
                password: same ? password : gatewayPassword
            )
        } else {
            gatewaySpec = nil
        }

        return RDPSessionSpec(
            hostname: node.hostname,
            port: node.port,
            username: split.username,
            domain: split.domain,
            password: password,
            authenticationLevelCode: authCode,
            gateway: gatewaySpec
        )
    }
}
