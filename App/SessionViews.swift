// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit

/// What the tab bar may ask of a session's view without knowing its kind.
@MainActor
protocol SessionPreviewing: AnyObject {
    /// The session as it looks right now, nil when there is nothing to show yet.
    func previewImage() -> CGImage?
    /// Flush any active session log snapshot and restore user scrollback limits.
    func finalizeSessionRecording()
}

extension SessionPreviewing {
    func finalizeSessionRecording() {}
}

/// Writes a terminal buffer snapshot to disk when recording stops, a tab closes,
/// or the application terminates—avoiding per-chunk I/O overhead during large outputs.
final class SessionLogRecorder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "pl.aysman.GhostSocket.session-log")
    private(set) var fileURL: URL?
    private(set) var includeTimestamps: Bool
    private(set) var maskSecrets: Bool
    private var maskNextLine = false

    private static let formatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "en_US_POSIX")
        df.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return df
    }()

    init(includeTimestamps: Bool = true, maskSecrets: Bool = true) {
        self.includeTimestamps = includeTimestamps
        self.maskSecrets = maskSecrets
    }

    var isRecording: Bool {
        queue.sync { fileURL != nil }
    }

    func prepare(to url: URL, includeTimestamps: Bool, maskSecrets: Bool) throws {
        let fm = FileManager.default
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: url.path) {
            let ok = fm.createFile(
                atPath: url.path,
                contents: Data(),
                attributes: [.posixPermissions: NSNumber(value: Int16(0o600))]
            )
            guard ok else {
                throw NSError(domain: NSCocoaErrorDomain, code: NSFileWriteNoPermissionError)
            }
        }
        try? fm.setAttributes([.posixPermissions: NSNumber(value: Int16(0o600))], ofItemAtPath: url.path)
        queue.sync {
            self.fileURL = url
            self.includeTimestamps = includeTimestamps
            self.maskSecrets = maskSecrets
            self.maskNextLine = false
        }
    }

    func setIncludeTimestamps(_ enabled: Bool) {
        queue.sync {
            self.includeTimestamps = enabled
        }
    }

    func setMaskSecrets(_ enabled: Bool) {
        queue.sync {
            self.maskSecrets = enabled
            if !enabled {
                self.maskNextLine = false
            }
        }
    }

    /// Write the captured buffer slice once recording stops or the session ends.
    func commitSnapshot(data: Data, synchronous: Bool = false) {
        let work = {
            guard let url = self.fileURL else { return }
            self.fileURL = nil
            self.maskNextLine = false
            guard !data.isEmpty else { return }

            let payload: Data
            if !self.includeTimestamps && !self.maskSecrets {
                payload = data
            } else {
                let text = String(decoding: data, as: UTF8.self)
                let ts = Self.formatter.string(from: Date())
                var out = ""
                out.reserveCapacity(text.count + (self.includeTimestamps ? text.count / 8 : 0))
                text.enumerateLines { line, _ in
                    let processed = self.maskSecrets ? self.redactSensitiveLine(line) : line
                    if self.includeTimestamps {
                        out.append("[\(ts)] ")
                    }
                    out.append(processed)
                    out.append("\n")
                }
                payload = out.data(using: .utf8) ?? data
            }

            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                try? handle.seekToEnd()
                try? handle.write(contentsOf: payload)
            }
        }

        if synchronous {
            queue.sync(execute: work)
        } else {
            queue.async(execute: work)
        }
    }

    func cancel() {
        queue.sync {
            self.fileURL = nil
            self.maskNextLine = false
        }
    }

    // Mask credential prompt responses and sensitive key=value assignments before writing logs.
    private func redactSensitiveLine(_ line: String) -> String {
        let lower = line.lowercased()

        if self.maskNextLine {
            self.maskNextLine = false
            return "***REDACTED***"
        }

        let promptIndicators = ["password", "passcode", "secret", "passphrase", "pin"]
        if promptIndicators.contains(where: { lower.contains($0) }) && (lower.contains(":") || lower.contains("?")) {
            self.maskNextLine = true
        }

        let sensitiveKeys = ["password=", "passwd=", "secret=", "token=", "api_key=", "apikey=", "passphrase="]
        for key in sensitiveKeys {
            if let range = line.range(of: key, options: .caseInsensitive) {
                let prefix = String(line[..<range.upperBound])
                return prefix + "***REDACTED***"
            }
        }

        return line
    }
}

/// Session id -> its live view, for the parts of the window that are not the view itself:
/// the preview under a hovered tab and the connection info window. Weak, so a closed tab
/// simply disappears from it.
@MainActor
final class SessionViews {
    private var recorders: [UUID: SessionLogRecorder] = [:]
    private var terminationObserver: Any?

    func recorder(for id: UUID) -> SessionLogRecorder {
        if let existing = recorders[id] { return existing }
        let created = SessionLogRecorder()
        recorders[id] = created
        return created
    }

    static let shared = SessionViews()

    private init() {
        terminationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.finalizeAllRecordings()
            }
        }
    }

    private final class Box { weak var view: SessionPreviewing?; init(_ v: SessionPreviewing) { view = v } }
    private var map: [UUID: Box] = [:]

    func register(_ id: UUID, _ view: SessionPreviewing) {
        map = map.filter { $0.value.view != nil }
        recorders = recorders.filter { $0.key == id || map[$0.key] != nil }
        map[id] = Box(view)
    }

    func view(for id: UUID) -> SessionPreviewing? { map[id]?.view }

    func finalizeAllRecordings() {
        for (_, box) in map {
            box.view?.finalizeSessionRecording()
        }
    }
}
