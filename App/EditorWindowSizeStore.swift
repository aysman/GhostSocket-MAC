// SPDX-License-Identifier: GPL-2.0-or-later
// GhostSocket — Copyright (c) 2026 Razvan Cremenescu
// See LICENSE for full text.

import AppKit
import Foundation

enum EditorWindowSizeStore {
    static let minimumSize = NSSize(width: 760, height: 520)
    static let defaultSize = NSSize(width: 900, height: 620)

    static func storedSize(for storageKind: String) -> NSSize {
        let defaults = UserDefaults.standard
        let widthKey = "GhostSocket.EditorWindow.\(storageKind).Width"
        let heightKey = "GhostSocket.EditorWindow.\(storageKind).Height"

        let width = defaults.double(forKey: widthKey)
        let height = defaults.double(forKey: heightKey)

        guard width.isFinite,
              height.isFinite,
              width > 0,
              height > 0 else {
            return defaultSize
        }

        return NSSize(
            width: max(CGFloat(width), minimumSize.width),
            height: max(CGFloat(height), minimumSize.height)
        )
    }
}

/// Makes the SwiftUI sheet resizable and remembers a separate size for folders and connections.
