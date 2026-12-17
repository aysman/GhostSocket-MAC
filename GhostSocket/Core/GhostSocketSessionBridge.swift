import MRNGCore
import Foundation

/// Warstwa integracyjna GhostSocket rozszerzająca bazę o koordynację schowka, walidację transferów i zdarzenia sesji.
@MainActor
final class GhostSocketSessionBridge {
    private let clipboard = ClipboardCoordinator.shared
    private let transferPolicy = GhostSocketDirectTransferPolicy()

    func sendTextToClipboard(_ text: String) {
        clipboard.copyText(text)
    }

    func fetchClipboardText() -> String? {
        clipboard.readText()
    }

    func stageFilesForClipboard(_ paths: [String]) {
        let urls = paths.map { URL(fileURLWithPath: $0) }
        clipboard.copyFileURLs(urls)
    }

    func fetchStagedFileURLs() -> [URL] {
        clipboard.readFileURLs()
    }

    func validateDirectTransfer(urls: [URL]) -> GhostSocketTransferValidationResult {
        let paths = urls.map(\.path)
        return transferPolicy.validate(paths: paths)
    }
}
