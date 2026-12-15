// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import Foundation

/// One machine on the way to the target: what `ssh -J` needs in order to dial it,
/// and the password to answer with should it ask for one.
public struct ConnectionHop: Sendable, Equatable {
    public let user: String
    public let host: String
    public let port: Int
    public let password: String

    public init(user: String, host: String, port: Int, password: String) {
        self.user = user
        self.host = host
        self.port = port
        self.password = password
    }

    /// `ssh -J` reads hops as `[user@]host[:port]`. The port is left off when it is
    /// the default, because a chain reads better without `:22` on every link.
    public var spec: String {
        // ssh takes a bare colon as the port separator, so a literal IPv6 address has
        // to be bracketed or its own colons are read as one.
        let literal = host.contains(":") ? "[\(host)]" : host
        let hostPort = port == 22 ? literal : "\(literal):\(port)"
        return user.isEmpty ? hostPort : "\(user)@\(hostPort)"
    }
}

public enum ConnectionHopResolver {
    public static func hops(
        for node: MRNGNode,
        resolveNode: (String) -> MRNGNode?,
        decryptPassword: (MRNGNode) -> String
    ) -> [ConnectionHop] {
        guard node.protocolType == "SSH1" || node.protocolType == "SSH2" else { return [] }
        return node.jumpChain(resolve: resolveNode)
            .map {
                ConnectionHop(
                    user: $0.username,
                    host: $0.hostname,
                    port: $0.port,
                    password: decryptPassword($0)
                )
            }
    }
}
