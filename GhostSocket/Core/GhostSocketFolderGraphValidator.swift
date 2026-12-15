import Foundation

/// Walidacja grafu folderów: wykrywa duplikaty ID, brakujących rodziców oraz cykle (np. A -> B -> A).
public struct GhostSocketFolderNode: Sendable {
    public let id: UUID
    public let parentId: UUID?
    public let name: String
    public let fullPath: String?

    public init(id: UUID, parentId: UUID?, name: String, fullPath: String? = nil) {
        self.id = id
        self.parentId = parentId
        self.name = name
        self.fullPath = fullPath
    }
}

public enum GhostSocketFolderGraphError: LocalizedError, Sendable, Equatable {
    case duplicateId(UUID)
    case selfParent(String)
    case missingParent(folder: String, parentId: UUID)
    case cycleDetected(String)

    public var errorDescription: String? {
        switch self {
        case .duplicateId(let id):
            return "Hierarchia folderów zawiera zduplikowane ID '\(id.uuidString)'."
        case .selfParent(let desc):
            return "Niepoprawna hierarchia folderów: '\(desc)' wskazuje sam na siebie jako folder nadrzędny."
        case .missingParent(let folder, let parentId):
            return "Niepoprawna hierarchia folderów: '\(folder)' odwołuje się do nieistniejącego rodzica '\(parentId.uuidString)'."
        case .cycleDetected(let cyclePath):
            return "Wykryto cykl w hierarchii folderów: \(cyclePath)."
        }
    }
}

public enum GhostSocketFolderGraphValidator {
    private enum VisitState {
        case visiting
        case completed
    }

    public static func validate(_ folders: [GhostSocketFolderNode]) throws {
        var byId: [UUID: GhostSocketFolderNode] = [:]
        byId.reserveCapacity(folders.count)

        for folder in folders {
            if byId.updateValue(folder, forKey: folder.id) != nil {
                throw GhostSocketFolderGraphError.duplicateId(folder.id)
            }
        }

        for folder in folders {
            if folder.parentId == folder.id {
                throw GhostSocketFolderGraphError.selfParent(describe(folder))
            }
            if let parentId = folder.parentId, byId[parentId] == nil {
                throw GhostSocketFolderGraphError.missingParent(folder: describe(folder), parentId: parentId)
            }
        }

        var states: [UUID: VisitState] = [:]
        for start in folders {
            if states[start.id] == .completed {
                continue
            }
            try validateParentChainIteratively(start: start, byId: byId, states: &states)
        }
    }

    private static func validateParentChainIteratively(
        start: GhostSocketFolderNode,
        byId: [UUID: GhostSocketFolderNode],
        states: inout [UUID: VisitState]
    ) throws {
        var chain: [GhostSocketFolderNode] = []
        var chainIndex: [UUID: Int] = [:]
        var current: GhostSocketFolderNode? = start

        while let node = current {
            if states[node.id] == .completed {
                break
            }

            if let cycleStartIndex = chainIndex[node.id] {
                let cycleNodes = Array(chain[cycleStartIndex...]) + [node]
                let formatted = cycleNodes.map(describe).joined(separator: " -> ")
                throw GhostSocketFolderGraphError.cycleDetected(formatted)
            }

            chainIndex[node.id] = chain.count
            chain.append(node)
            states[node.id] = .visiting

            if let parentId = node.parentId {
                current = byId[parentId]
            } else {
                current = nil
            }
        }

        for node in chain {
            states[node.id] = .completed
        }
    }

    private static func describe(_ folder: GhostSocketFolderNode) -> String {
        if let fullPath = folder.fullPath, !fullPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "\(fullPath) (\(folder.id.uuidString))"
        }
        return "\(folder.name) (\(folder.id.uuidString))"
    }
}
