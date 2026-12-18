import Foundation

/// Session termination diagnostics for SSH and RDP with FreeRDP error code handling and terminal output normalization.
public enum GhostSocketTerminationReason: Sendable {
    case normalExit
    case authenticationFailed
    case hostNotFound
    case connectionRefused
    case connectionTimeout
    case networkUnreachable
    case transportFailure
    case connectionReset
    case brokenPipe
    case hostKeyChanged
    case hostKeyVerificationFailed
    case noSupportedAuthenticationMethod
    case remoteClosed
    case remoteLogoff
    case administrativeDisconnect
    case cipherMismatch
    case accessDenied
    case licenseError
    case cancelled
    case tlsFailure
    case idleTimeout
    case unknown
}

public struct GhostSocketTerminationMessage: Sendable {
    public let title: String
    public let message: String
    public let technicalDetails: String
    public let reason: GhostSocketTerminationReason
    public let isError: Bool
}

public enum GhostSocketSessionTerminationMessages {
    private static let translatorLock = NSLock()
    private static var _defaultTranslator: @Sendable (String) -> String = { $0 }

    /// Default translator injected by the application layer (thread-safe).
    public static var defaultTranslator: @Sendable (String) -> String {
        get {
            translatorLock.lock()
            defer { translatorLock.unlock() }
            return _defaultTranslator
        }
        set {
            translatorLock.lock()
            _defaultTranslator = newValue
            translatorLock.unlock()
        }
    }

    public static func forSsh(exitCode: Int32, output: String, translate: (String) -> String = GhostSocketSessionTerminationMessages.defaultTranslator) -> GhostSocketTerminationMessage {
        let finalLine = String(format: translate("Termination.SSH.ExitCodeDetail"), Int(exitCode))
        let details = buildDetails(output: output, finalLine: finalLine)
        if exitCode == 0 {
            return info(
                title: translate("Termination.SSH.Normal.Title"),
                message: translate("Termination.SSH.Normal.Body"),
                details: details,
                reason: .normalExit
            )
        }
        if contains(output, "Permission denied") || contains(output, "Too many authentication failures") {
            let tooMany = contains(output, "Too many authentication failures")
            let msg = tooMany
                ? translate("Termination.SSH.TooManyAuth.Body")
                : translate("Termination.SSH.AuthFailed.Body")
            return error(
                title: translate("Termination.SSH.AuthFailed.Title"),
                message: msg,
                details: details,
                reason: .authenticationFailed
            )
        }
        if contains(output, "Could not resolve hostname") {
            return error(
                title: translate("Termination.SSH.HostNotFound.Title"),
                message: translate("Termination.SSH.HostNotFound.Body"),
                details: details,
                reason: .hostNotFound
            )
        }
        if contains(output, "Connection refused") {
            return error(
                title: translate("Termination.SSH.ConnectionRefused.Title"),
                message: translate("Termination.SSH.ConnectionRefused.Body"),
                details: details,
                reason: .connectionRefused
            )
        }
        if contains(output, "Connection timed out") || contains(output, "Operation timed out") {
            return error(
                title: translate("Termination.SSH.Timeout.Title"),
                message: translate("Termination.SSH.Timeout.Body"),
                details: details,
                reason: .connectionTimeout
            )
        }
        if contains(output, "No route to host") || contains(output, "Network is unreachable") {
            return error(
                title: translate("Termination.SSH.NetworkUnreachable.Title"),
                message: translate("Termination.SSH.NetworkUnreachable.Body"),
                details: details,
                reason: .networkUnreachable
            )
        }
        if contains(output, "REMOTE HOST IDENTIFICATION HAS CHANGED") {
            return error(
                title: translate("Termination.SSH.HostKeyChanged.Title"),
                message: translate("Termination.SSH.HostKeyChanged.Body"),
                details: details,
                reason: .hostKeyChanged
            )
        }
        if contains(output, "Host key verification failed") {
            return error(
                title: translate("Termination.SSH.HostKeyFailed.Title"),
                message: translate("Termination.SSH.HostKeyFailed.Body"),
                details: details,
                reason: .hostKeyVerificationFailed
            )
        }
        if contains(output, "No supported authentication methods available") {
            return error(
                title: translate("Termination.SSH.NoAuthMethods.Title"),
                message: translate("Termination.SSH.NoAuthMethods.Body"),
                details: details,
                reason: .noSupportedAuthenticationMethod
            )
        }
        if contains(output, "Connection reset by peer") {
            return error(
                title: translate("Termination.SSH.ConnectionReset.Title"),
                message: translate("Termination.SSH.ConnectionReset.Body"),
                details: details,
                reason: .connectionReset
            )
        }
        if contains(output, "Broken pipe") {
            return error(
                title: translate("Termination.SSH.BrokenPipe.Title"),
                message: translate("Termination.SSH.BrokenPipe.Body"),
                details: details,
                reason: .brokenPipe
            )
        }
        if contains(output, "Received disconnect") {
            return error(
                title: translate("Termination.SSH.RemoteClosed.Title"),
                message: translate("Termination.SSH.RemoteClosed.Body"),
                details: details,
                reason: .remoteClosed
            )
        }
        if contains(output, "closed by remote host") ||
            contains(output, "Timeout, server") ||
            contains(output, "client_loop: send disconnect") ||
            contains(output, "Connection closed by") {
            return info(
                title: translate("Termination.SSH.IdleTimeout.Title"),
                message: translate("Termination.SSH.IdleTimeout.Body"),
                details: details,
                reason: .idleTimeout
            )
        }
        if contains(output, "Connection to ") && contains(output, "closed.") {
            return info(
                title: translate("Termination.SSH.RemoteClosed.Title"),
                message: translate("Termination.SSH.RemoteClosed.Body"),
                details: details,
                reason: .remoteClosed
            )
        }
        if contains(output, "no matching cipher found") ||
            contains(output, "no matching key exchange method found") ||
            contains(output, "no matching host key type found") ||
            contains(output, "no matching MAC found") ||
            contains(output, "Unable to negotiate with") {
            return error(
                title: translate("Termination.SSH.NegotiationFailed.Title"),
                message: translate("Termination.SSH.NegotiationFailed.Body"),
                details: details,
                reason: .cipherMismatch
            )
        }
        if contains(output, "kex_exchange_identification") {
            return error(
                title: translate("Termination.SSH.BannerFailed.Title"),
                message: translate("Termination.SSH.BannerFailed.Body"),
                details: details,
                reason: .connectionReset
            )
        }
        if contains(output, "Administratively prohibited") ||
            contains(output, "channel open failed") {
            return error(
                title: translate("Termination.SSH.AdminProhibited.Title"),
                message: translate("Termination.SSH.AdminProhibited.Body"),
                details: details,
                reason: .accessDenied
            )
        }
        return error(
            title: translate("Termination.SSH.Unknown.Title"),
            message: translate("Termination.SSH.Unknown.Body"),
            details: details,
            reason: .unknown
        )
    }

    public static func forRdp(errorCode: UInt32, wasConnected: Bool, translate: (String) -> String = GhostSocketSessionTerminationMessages.defaultTranslator) -> GhostSocketTerminationMessage {
        let hex = String(format: "0x%08X", errorCode)
        switch errorCode {
        case 0x00020005:
            return error(
                title: translate("Termination.RDP.HostNotFound.Title"),
                message: translate("RDP.Reason.HostNotFound"),
                details: "ERRCONNECT_DNS_NAME_NOT_FOUND [\(hex)]",
                reason: .hostNotFound
            )
        case 0x00020009:
            return error(
                title: translate("Termination.RDP.AuthFailed.Title"),
                message: translate("Termination.RDP.AuthFailed.Body"),
                details: "ERRCONNECT_AUTHENTICATION_FAILED [\(hex)]",
                reason: .authenticationFailed
            )
        case 0x0002000B:
            return info(
                title: translate("Termination.RDP.Cancelled.Title"),
                message: translate("Termination.RDP.Cancelled.Body"),
                details: "ERRCONNECT_CONNECT_CANCELLED [\(hex)]",
                reason: .cancelled
            )
        case 0x0002000C:
            return error(
                title: translate("Termination.RDP.TLSFailed.Title"),
                message: translate("Termination.RDP.TLSFailed.Body"),
                details: "ERRCONNECT_TLS_CONNECT_FAILED [\(hex)]",
                reason: .tlsFailure
            )
        case 0x0002000D:
            return error(
                title: translate("Termination.RDP.TransportFailed.Title"),
                message: translate("RDP.Reason.Unreachable"),
                details: "ERRCONNECT_CONNECT_TRANSPORT_FAILED [\(hex)]",
                reason: .transportFailure
            )
        case 0x0002000E:
            return error(
                title: translate("Termination.RDP.SecurityNegoFailed.Title"),
                message: translate("Termination.RDP.SecurityNegoFailed.Body"),
                details: "ERRCONNECT_SECURITY_NEGO_CONNECT_FAILED [\(hex)]",
                reason: .tlsFailure
            )
        case 0x00020014:
            return error(
                title: translate("Termination.RDP.LogonFailed.Title"),
                message: translate("Termination.RDP.LogonFailed.Body"),
                details: "ERRCONNECT_LOGON_FAILURE [\(hex)]",
                reason: .authenticationFailed
            )
        default:
            let detail = String(format: translate("Termination.RDP.ErrorCodeDetail"), hex)
            if wasConnected {
                return error(
                    title: translate("Termination.RDP.UnexpectedEnd.Title"),
                    message: translate("Termination.RDP.UnexpectedEnd.Body"),
                    details: detail,
                    reason: .unknown
                )
            }
            return error(
                title: translate("Termination.RDP.ConnectFailed.Title"),
                message: translate("Termination.RDP.ConnectFailed.Body"),
                details: detail,
                reason: .unknown
            )
        }
    }

    public static func forRdpDisconnect(
        lastError: UInt32,
        errorInfo: UInt32,
        pollStatus: Int32,
        wasConnected: Bool,
        translate: (String) -> String = GhostSocketSessionTerminationMessages.defaultTranslator
    ) -> GhostSocketTerminationMessage {
        let encoded = errorInfo != 0 ? errorInfo : lastError
        let info = encoded & 0x0000FFFF
        let technical = String(
            format: "FreeRDP poll status: %d. Last error: 0x%08X. Error info: 0x%08X.",
            pollStatus, lastError, encoded
        )

        switch info {
        case 0x0001:
            return error(
                title: translate("Termination.RDP.Disconnected.Title"),
                message: translate("RDP.Reason.ByAdmin"),
                details: technical + " ERRINFO_RPC_INITIATED_DISCONNECT.",
                reason: .administrativeDisconnect
            )
        case 0x0002:
            return error(
                title: translate("Termination.RDP.LoggedOff.Title"),
                message: translate("RDP.Reason.LoggedOffByAdmin"),
                details: technical + " ERRINFO_RPC_INITIATED_LOGOFF.",
                reason: .remoteLogoff
            )
        case 0x0003:
            return error(
                title: translate("Termination.RDP.IdleTimeout.Title"),
                message: translate("RDP.Reason.IdleTimeout"),
                details: technical + " ERRINFO_IDLE_TIMEOUT.",
                reason: .idleTimeout
            )
        case 0x0004:
            return error(
                title: translate("Termination.RDP.LogonTimeout.Title"),
                message: translate("RDP.Reason.LogonTimeout"),
                details: technical + " ERRINFO_LOGON_TIMEOUT.",
                reason: .connectionTimeout
            )
        case 0x0005:
            return error(
                title: translate("Termination.RDP.TakenOver.Title"),
                message: translate("RDP.Reason.TakenOver"),
                details: technical + " ERRINFO_DISCONNECTED_BY_OTHER_CONNECTION.",
                reason: .administrativeDisconnect
            )
        case 0x0009:
            return error(
                title: translate("Termination.RDP.InsufficientPrivileges.Title"),
                message: translate("Termination.RDP.InsufficientPrivileges.Body"),
                details: technical + " ERRINFO_SERVER_INSUFFICIENT_PRIVILEGES.",
                reason: .accessDenied
            )
        case 0x000B:
            return Self.info(
                title: translate("Termination.RDP.RemoteClosed.Title"),
                message: translate("Termination.RDP.RemoteClosed.Body"),
                details: technical + " ERRINFO_CLOSE_STACK_ON_DRIVER_FAILURE.",
                reason: .remoteClosed
            )
        case 0x0100...0x0109:
            return error(
                title: translate("Termination.RDP.LicenseError.Title"),
                message: translate("Termination.RDP.LicenseError.Body"),
                details: technical + " ERRINFO_LICENSE_ERROR.",
                reason: .licenseError
            )
        case 0x0409:
            return Self.info(
                title: translate("Termination.RDP.Cancelled.Title"),
                message: translate("Termination.RDP.Cancelled.Body"),
                details: technical + " ERRINFO_CB_CONNECTION_CANCELLED.",
                reason: .cancelled
            )
        default:
            let base = forRdp(errorCode: lastError, wasConnected: wasConnected, translate: translate)
            return GhostSocketTerminationMessage(
                title: base.title,
                message: base.message,
                technicalDetails: technical,
                reason: base.reason,
                isError: base.isError
            )
        }
    }

    private static func contains(_ text: String, _ needle: String) -> Bool {
        normalize(text).range(of: normalize(needle), options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }

    private static func normalize(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        var out = ""
        out.reserveCapacity(text.count)
        var pendingSpace = false
        let chars = Array(text)
        var i = 0

        while i < chars.count {
            let c = chars[i]
            // Skip ANSI CSI escape sequences (\u{001B}[...)
            if c == "\u{001B}" && i + 1 < chars.count && chars[i + 1] == "[" {
                i += 2
                while i < chars.count {
                    let v = chars[i].asciiValue ?? 0
                    if v >= 0x40 && v <= 0x7E {
                        i += 1
                        break
                    }
                    i += 1
                }
                continue
            }
            if c == "\0" || c.unicodeScalars.allSatisfy({ CharacterSet.illegalCharacters.contains($0) }) {
                i += 1
                continue
            }
            if c.isWhitespace || c.isNewline {
                pendingSpace = !out.isEmpty
                i += 1
                continue
            }
            if pendingSpace {
                out.append(" ")
                pendingSpace = false
            }
            out.append(c)
            i += 1
        }
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func buildDetails(output: String, finalLine: String) -> String {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? finalLine : trimmed + "\n" + finalLine
    }

    private static func info(
        title: String,
        message: String,
        details: String,
        reason: GhostSocketTerminationReason
    ) -> GhostSocketTerminationMessage {
        GhostSocketTerminationMessage(title: title, message: message, technicalDetails: details, reason: reason, isError: false)
    }

    private static func error(
        title: String,
        message: String,
        details: String,
        reason: GhostSocketTerminationReason
    ) -> GhostSocketTerminationMessage {
        GhostSocketTerminationMessage(title: title, message: message, technicalDetails: details, reason: reason, isError: true)
    }
}
