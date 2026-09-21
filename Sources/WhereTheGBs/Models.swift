import Foundation

struct ScanRecord: Identifiable, Hashable, Sendable {
    enum Status: String, Sendable {
        case running
        case completed
        case cancelled
        case failed
    }

    let id: UUID
    let startedAt: Date
    let finishedAt: Date?
    let rootPath: String
    let volumeName: String
    let totalCapacity: Int64
    let freeSpace: Int64
    let status: Status
    let itemCount: Int
    let errorCount: Int
    let excludedCloudCount: Int
    let includedCloudProviders: [String]
    let hadFullDiskAccess: Bool

    var scopeDescription: String {
        includedCloudProviders.isEmpty
            ? "Sans stockage cloud"
            : includedCloudProviders.joined(separator: ", ")
    }
}

struct CloudProvider: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let path: String
}

struct StorageEntry: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case directory
        case file
        case symbolicLink
        case aggregate
        case excludedCloud
        case other

        var symbolName: String {
            switch self {
            case .directory: "folder.fill"
            case .file: "doc.fill"
            case .symbolicLink: "link"
            case .aggregate: "square.stack.3d.up.fill"
            case .excludedCloud: "cloud.slash.fill"
            case .other: "questionmark.square.dashed"
            }
        }
    }

    var id: String { path }

    let scanID: UUID
    let path: String
    let parentPath: String?
    let name: String
    let kind: Kind
    let logicalSize: Int64
    let allocatedSize: Int64
    let modificationDate: Date?
    let isPackage: Bool
    let isHidden: Bool
    let readError: String?
    var previousAllocatedSize: Int64?

    var delta: Int64? {
        previousAllocatedSize.map { allocatedSize - $0 }
    }

    var isDirectory: Bool { kind == .directory }
}

struct StorageChange: Identifiable, Hashable, Sendable {
    var id: String { path }

    enum State: String, Sendable {
        case added
        case removed
        case changed
    }

    let path: String
    let name: String
    let kind: StorageEntry.Kind
    let currentSize: Int64
    let previousSize: Int64
    let state: State

    var delta: Int64 { currentSize - previousSize }
}

struct ScanProgress: Sendable {
    let currentPath: String
    let itemCount: Int
    let bytesSeen: Int64
    let errorCount: Int

    static let idle = ScanProgress(currentPath: "", itemCount: 0, bytesSeen: 0, errorCount: 0)
}

enum ByteCount {
    static let formatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.allowedUnits = [.useKB, .useMB, .useGB, .useTB]
        formatter.countStyle = .file
        formatter.includesUnit = true
        formatter.isAdaptive = true
        return formatter
    }()

    static func string(_ bytes: Int64) -> String {
        formatter.string(fromByteCount: bytes)
    }

    static func signedString(_ bytes: Int64) -> String {
        let prefix = bytes > 0 ? "+" : ""
        return prefix + formatter.string(fromByteCount: bytes)
    }
}
