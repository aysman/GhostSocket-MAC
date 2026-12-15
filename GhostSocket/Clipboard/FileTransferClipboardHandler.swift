import Foundation

/// Pomocnicza obsługa ścieżek plików i katalogów przeznaczonych do transferu przez schowek / sesję.
struct FileTransferClipboardHandler {
    func normalizeExistingFiles(_ urls: [URL]) -> [URL] {
        let fm = FileManager.default
        return urls.filter { url in
            guard url.isFileURL else { return false }
            let vals = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            if vals?.isSymbolicLink == true || vals?.isRegularFile != true {
                return false
            }
            var isDir: ObjCBool = false
            return fm.fileExists(atPath: url.path, isDirectory: &isDir) && !isDir.boolValue
        }
    }

    func totalSizeBytes(for urls: [URL]) -> Int64 {
        let fm = FileManager.default
        var total: Int64 = 0
        for url in normalizeExistingFiles(urls) {
            if let attrs = try? fm.attributesOfItem(atPath: url.path),
               let size = attrs[.size] as? NSNumber {
                total += size.int64Value
            }
        }
        return total
    }
}
