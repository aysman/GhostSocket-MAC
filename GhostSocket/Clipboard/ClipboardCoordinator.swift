import AppKit
import Foundation

/// Koordynator schowka (tekst oraz pliki) działający bezpiecznie na głównym aktorze (bez ryzyka deadlocka).
@MainActor
final class ClipboardCoordinator {

    static let shared = ClipboardCoordinator()

    private let pasteboard = NSPasteboard.general
    private let fileHandler = FileTransferClipboardHandler()

    private init() {}

    @discardableResult
    func copyText(_ text: String) -> Bool {
        pasteboard.clearContents()
        return pasteboard.setString(text, forType: .string)
    }

    var currentChangeCount: Int {
        pasteboard.changeCount
    }

    func readText() -> String? {
        pasteboard.string(forType: .string)
    }

    func copyFileURLs(_ urls: [URL]) {
        let validURLs = fileHandler.normalizeExistingFiles(urls)
        guard !validURLs.isEmpty else {
            return
        }
        pasteboard.clearContents()
        pasteboard.writeObjects(validURLs as [NSURL])
    }

    func readFileURLs() -> [URL] {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [
            .urlReadingFileURLsOnly: true
        ]
        let items = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: options
        ) as? [URL] ?? []

        return fileHandler.normalizeExistingFiles(items)
    }
}