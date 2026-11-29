import Foundation

struct ScanRecord: Identifiable, Hashable, Sendable, Encodable {
    enum Status: String, Sendable, Encodable {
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
    /// Measurement rules evolve; scans from different engines are never compared.
    var engineVersion: Int = DiskScanner.engineVersion
    /// Items below this size are counted in their folder without being stored.
    var minimumRecordedSize: Int64 = DiskScanner.defaultMinimumRecordedFileSize

    var scopeDescription: String {
        includedCloudProviders.isEmpty
            ? String(localized: "No cloud storage")
            : includedCloudProviders.joined(separator: ", ")
    }

    var usesCurrentEngine: Bool { engineVersion == DiskScanner.engineVersion }

    func isComparable(with other: ScanRecord) -> Bool {
        status == .completed
            && other.status == .completed
            && id != other.id
            && rootPath == other.rootPath
            && engineVersion == other.engineVersion
            && includedCloudProviders == other.includedCloudProviders
            && hadFullDiskAccess == other.hadFullDiskAccess
    }
}

struct CloudProvider: Identifiable, Hashable, Sendable {
    var id: String { name }
    let name: String
    let path: String
}

struct StorageEntry: Identifiable, Hashable, Sendable, Encodable {
    enum Kind: String, Sendable, Encodable {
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
    /// Bytes this file shares with APFS clones: they occupy the disk only once.
    var sharedSize: Int64 = 0
    /// Present in the reference scan only: gone, or now below the recording threshold.
    var isRemoved = false

    var delta: Int64? {
        previousAllocatedSize.map { allocatedSize - $0 }
    }

    var isDirectory: Bool { kind == .directory }
    var canExpand: Bool { isDirectory && !isRemoved }
    var canReveal: Bool { kind != .aggregate && !isRemoved }
    var isMeasured: Bool { kind != .excludedCloud }
}

struct StorageChange: Identifiable, Hashable, Sendable {
    var id: String { path }

    /// `added` and `removed` mean the item is recorded in one scan only: it may also
    /// have been below the recording threshold in the other one.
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
    var sharedSize: Int64 = 0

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
    static let formatter = ByteCountFormatStyle(
        style: .file,
        allowedUnits: [.kb, .mb, .gb, .tb],
        spellsOutZero: false,
        locale: .autoupdatingCurrent
    )

    static func string(_ bytes: Int64) -> String {
        formatter.format(bytes)
    }

    static func signedString(_ bytes: Int64) -> String {
        let prefix = bytes > 0 ? "+" : ""
        return prefix + formatter.format(bytes)
    }
}
