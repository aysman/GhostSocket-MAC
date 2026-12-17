#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation

/// Polityka walidacji bezpośredniego transferu plików w sesji RDP (przeniesiona z GhostSocket).
public struct GhostSocketTransferLimits: Sendable {
    public static let maximumFileBytes: Int64 = 50 * 1024 * 1024
    public static let maximumFileCount: Int = 10
    public static let maximumQueueBytes: Int64 = 500 * 1024 * 1024
}

public enum GhostSocketTransferViolationKind: Sendable {
    case emptySelection
    case fileMissing
    case notARegularFile
    case symbolicLinkNotAllowed
    case fileUnreadable
    case fileChangedDuringValidation
    case singleFileTooLarge
    case tooManyFiles
    case queueTooLarge
}

public struct GhostSocketTransferViolation: Sendable {
    public let kind: GhostSocketTransferViolationKind
    public let path: String?
    public let message: String
    public let actualValue: Int64?
    public let limitValue: Int64?

    public init(
        kind: GhostSocketTransferViolationKind,
        path: String?,
        message: String,
        actualValue: Int64? = nil,
        limitValue: Int64? = nil
    ) {
        self.kind = kind
        self.path = path
        self.message = message
        self.actualValue = actualValue
        self.limitValue = limitValue
    }
}

public struct GhostSocketTransferFile: Sendable {
    public let path: String
    public let name: String
    public let length: Int64
    public let lastWriteTimeUtc: Date
}

public struct GhostSocketTransferValidationResult: Sendable {
    public let files: [GhostSocketTransferFile]
    public let violations: [GhostSocketTransferViolation]
    public let totalBytes: Int64

    public var isAllowed: Bool { violations.isEmpty }
    public var fileCount: Int { files.count }
    public var shouldUseRedirectedDrive: Bool { !isAllowed }
}

public struct GhostSocketDirectTransferPolicy: Sendable {
    public init() {}

    public func validate(paths: [String]) -> GhostSocketTransferValidationResult {
        var seen = Set<String>()
        var normalizedPaths: [String] = []
        for raw in paths {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let standardized = URL(fileURLWithPath: trimmed).standardizedFileURL.path
            if seen.insert(standardized).inserted {
                normalizedPaths.append(standardized)
            }
        }

        var validFiles: [GhostSocketTransferFile] = []
        var violations: [GhostSocketTransferViolation] = []
        var totalBytes: Int64 = 0

        if normalizedPaths.isEmpty {
            violations.append(GhostSocketTransferViolation(
                kind: .emptySelection,
                path: nil,
                message: "Wybierz co najmniej jeden plik do bezpośredniego transferu."
            ))
        }

        if normalizedPaths.count > GhostSocketTransferLimits.maximumFileCount {
            violations.append(GhostSocketTransferViolation(
                kind: .tooManyFiles,
                path: nil,
                message: "Wybrano \(normalizedPaths.count) plików; limit to \(GhostSocketTransferLimits.maximumFileCount).",
                actualValue: Int64(normalizedPaths.count),
                limitValue: Int64(GhostSocketTransferLimits.maximumFileCount)
            ))
        }

        for path in normalizedPaths {
            validateSingleFile(path: path, validFiles: &validFiles, violations: &violations, totalBytes: &totalBytes)
        }

        if totalBytes > GhostSocketTransferLimits.maximumQueueBytes {
            violations.append(GhostSocketTransferViolation(
                kind: .queueTooLarge,
                path: nil,
                message: "Łączny rozmiar kolejki (\(Self.formatBytes(totalBytes))) przekracza limit \(Self.formatBytes(GhostSocketTransferLimits.maximumQueueBytes)).",
                actualValue: totalBytes,
                limitValue: GhostSocketTransferLimits.maximumQueueBytes
            ))
        }

        return GhostSocketTransferValidationResult(
            files: validFiles,
            violations: violations,
            totalBytes: totalBytes
        )
    }

    private func validateSingleFile(
        path: String,
        validFiles: inout [GhostSocketTransferFile],
        violations: inout [GhostSocketTransferViolation],
        totalBytes: inout Int64
    ) {
        let fm = FileManager.default
        let url = URL(fileURLWithPath: path)

        guard fm.fileExists(atPath: path) else {
            violations.append(GhostSocketTransferViolation(
                kind: .fileMissing,
                path: path,
                message: "Plik nie istnieje: \(path)"
            ))
            return
        }

        let resourceValues: URLResourceValues
        do {
            resourceValues = try url.resourceValues(forKeys: [
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .fileSizeKey,
                .contentModificationDateKey
            ])
        } catch {
            violations.append(GhostSocketTransferViolation(
                kind: .fileUnreadable,
                path: path,
                message: "Nie można odczytać atrybutów pliku: \(path). \(error.localizedDescription)"
            ))
            return
        }

        if resourceValues.isDirectory == true {
            violations.append(GhostSocketTransferViolation(
                kind: .notARegularFile,
                path: path,
                message: "Katalogi nie są obsługiwane w bezpośrednim transferze: \(path)"
            ))
            return
        }

        if resourceValues.isSymbolicLink == true {
            violations.append(GhostSocketTransferViolation(
                kind: .symbolicLinkNotAllowed,
                path: path,
                message: "Dowiązania symboliczne są zablokowane dla bezpośredniego transferu: \(path)"
            ))
            return
        }

        let initialSize = Int64(resourceValues.fileSize ?? 0)
        let initialModDate = resourceValues.contentModificationDate ?? .distantPast

        let fd = open(path, O_RDONLY | O_NOFOLLOW)
        if fd < 0 {
            if errno == ELOOP {
                violations.append(GhostSocketTransferViolation(
                    kind: .symbolicLinkNotAllowed,
                    path: path,
                    message: "Dowiązania symboliczne są zablokowane dla bezpośredniego transferu: \(path)"
                ))
            } else {
                let reason = String(cString: strerror(errno))
                violations.append(GhostSocketTransferViolation(
                    kind: .fileUnreadable,
                    path: path,
                    message: "Nie można otworzyć pliku do odczytu: \(path). \(reason)"
                ))
            }
            return
        }

        do {
            var st = stat()
            guard fstat(fd, &st) == 0 else {
                let reason = String(cString: strerror(errno))
                close(fd)
                violations.append(GhostSocketTransferViolation(
                    kind: .fileUnreadable,
                    path: path,
                    message: "Nie można odczytać metadanych pliku: \(path). \(reason)"
                ))
                return
            }
            guard (st.st_mode & S_IFMT) == S_IFREG else {
                close(fd)
                violations.append(GhostSocketTransferViolation(
                    kind: .notARegularFile,
                    path: path,
                    message: "Do bezpośredniego transferu dozwolone są tylko zwykłe pliki: \(path)"
                ))
                return
            }

            let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            _ = try handle.seekToEnd()
            try handle.close()
        } catch {
            violations.append(GhostSocketTransferViolation(
                kind: .fileUnreadable,
                path: path,
                message: "Nie można odczytać pliku: \(path). \(error.localizedDescription)"
            ))
            return
        }

        let afterValues = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let afterSize = Int64(afterValues?.fileSize ?? -1)
        let afterModDate = afterValues?.contentModificationDate

        if afterSize != initialSize || afterModDate != initialModDate {
            violations.append(GhostSocketTransferViolation(
                kind: .fileChangedDuringValidation,
                path: path,
                message: "Plik zmienił się podczas walidacji kolejki: \(path)"
            ))
            return
        }

        let fileEntry = GhostSocketTransferFile(
            path: path,
            name: url.lastPathComponent,
            length: initialSize,
            lastWriteTimeUtc: initialModDate
        )
        validFiles.append(fileEntry)
        totalBytes += initialSize

        if initialSize > GhostSocketTransferLimits.maximumFileBytes {
            violations.append(GhostSocketTransferViolation(
                kind: .singleFileTooLarge,
                path: path,
                message: "'\(url.lastPathComponent)' ma rozmiar \(Self.formatBytes(initialSize)); limit na plik to \(Self.formatBytes(GhostSocketTransferLimits.maximumFileBytes)).",
                actualValue: initialSize,
                limitValue: GhostSocketTransferLimits.maximumFileBytes
            ))
        }
    }

    public static func formatBytes(_ bytes: Int64) -> String {
        let mib = 1024.0 * 1024.0
        let gib = 1024.0 * 1024.0 * 1024.0
        let val = Double(bytes)
        if val >= gib {
            return String(format: "%.2f GiB", val / gib)
        }
        return String(format: "%.2f MiB", val / mib)
    }
}
