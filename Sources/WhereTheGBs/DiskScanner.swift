import Darwin
import Foundation

actor DiskScanner {
    static let defaultMinimumRecordedFileSize: Int64 = 8 * 1_024 * 1_024

    struct Options: Sendable {
        let includedCloudProviders: Set<String>
        let hasFullDiskAccess: Bool

        init(includedCloudProviders: Set<String>, hasFullDiskAccess: Bool = true) {
            self.includedCloudProviders = includedCloudProviders
            self.hasFullDiskAccess = hasFullDiskAccess
        }

        static let withoutClouds = Options(includedCloudProviders: [], hasFullDiskAccess: true)
    }

    private struct PendingDirectory {
        let path: String
        let parentPath: String?
        let name: String
        let level: Int
        let modificationDate: Date?
        let isPackage: Bool
        let isHidden: Bool
        var readError: String?
        var hasRecordedChild: Bool = false
        var logicalSize: Int64 = 0
        var allocatedSize: Int64 = 0
    }

    static var defaultRootURL: URL {
        let dataVolume = URL(fileURLWithPath: "/System/Volumes/Data", isDirectory: true)
        return FileManager.default.fileExists(atPath: dataVolume.path)
            ? dataVolume
            : URL(fileURLWithPath: "/", isDirectory: true)
    }

    private let database: StorageDatabase
    private let minimumRecordedFileSize: Int64

    init(
        database: StorageDatabase,
        minimumRecordedFileSize: Int64 = DiskScanner.defaultMinimumRecordedFileSize
    ) {
        self.database = database
        self.minimumRecordedFileSize = minimumRecordedFileSize
    }

    func scan(
        rootURL requestedRootURL: URL = DiskScanner.defaultRootURL,
        options: Options = .withoutClouds,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) throws -> UUID {
        let rootURL = Self.canonicalURL(for: requestedRootURL)
        let rootValues = try rootURL.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey
        ])
        let scanID = UUID()
        let record = ScanRecord(
            id: scanID,
            startedAt: Date(),
            finishedAt: nil,
            rootPath: rootURL.path,
            volumeName: rootValues.volumeName ?? "Macintosh HD",
            totalCapacity: Int64(rootValues.volumeTotalCapacity ?? 0),
            freeSpace: rootValues.volumeAvailableCapacityForImportantUsage ?? 0,
            status: .running,
            itemCount: 0,
            errorCount: 0,
            excludedCloudCount: 0,
            includedCloudProviders: options.includedCloudProviders.sorted(),
            hadFullDiskAccess: options.hasFullDiskAccess
        )
        let writer = try database.createWriter()
        try writer.begin(record)

        var pathPointers: [UnsafeMutablePointer<CChar>?] = [strdup(rootURL.path), nil]
        defer { free(pathPointers[0]) }
        guard let stream = fts_open(&pathPointers, FTS_PHYSICAL | FTS_XDEV | FTS_NOCHDIR, nil) else {
            writer.rollback()
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { fts_close(stream) }

        var directories: [PendingDirectory] = []
        var itemCount = 0
        var eventCount = 0
        var errorCount = 0
        var excludedCloudCount = 0
        var bytesSeen: Int64 = 0

        do {
            while let pointer = fts_read(stream) {
                try Task.checkCancellation()
                eventCount += 1
                let entry = pointer.pointee
                let info = entry.fts_info
                let path = String(cString: entry.fts_path)

                if info != UInt16(FTS_DP),
                   info != UInt16(FTS_DNR),
                   info != UInt16(FTS_ERR),
                   info != UInt16(FTS_NS) {
                    // A missing post-order event must never leave a directory open:
                    // otherwise the next sibling would be counted inside it.
                    try finalizeDirectories(
                        atOrDeeperThan: Int(entry.fts_level),
                        directories: &directories,
                        scanID: scanID,
                        writer: writer
                    )
                }

                switch info {
                case UInt16(FTS_D):
                    itemCount += 1
                    if let providerName = Self.cloudProviderName(for: path),
                       !options.includedCloudProviders.contains(providerName) {
                        guard fts_set(stream, pointer, FTS_SKIP) == 0 else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        excludedCloudCount += 1
                        try writer.insert(
                            StorageEntry(
                                scanID: scanID,
                                path: path,
                                parentPath: Self.parentPath(of: path),
                                name: providerName,
                                kind: .excludedCloud,
                                logicalSize: 0,
                                allocatedSize: 0,
                                modificationDate: nil,
                                isPackage: false,
                                isHidden: false,
                                readError: "Exclu de cette analyse selon la sélection des stockages cloud.",
                                previousAllocatedSize: nil
                            )
                        )
                        if !directories.isEmpty {
                            directories[directories.count - 1].hasRecordedChild = true
                        }
                        continue
                    }
                    let metadata = Self.metadata(from: entry.fts_statp)
                    let name = Self.name(for: path, rootPath: rootURL.path, volumeName: record.volumeName)
                    directories.append(
                        PendingDirectory(
                            path: path,
                            parentPath: entry.fts_level == 0 ? nil : Self.parentPath(of: path),
                            name: name,
                            level: Int(entry.fts_level),
                            modificationDate: metadata.modificationDate,
                            isPackage: Self.isPackage(path: path),
                            isHidden: name.hasPrefix("."),
                            readError: nil
                        )
                    )

                case UInt16(FTS_DP):
                    try finalizeDirectory(path: path, directories: &directories, scanID: scanID, writer: writer)

                case UInt16(FTS_DNR), UInt16(FTS_ERR), UInt16(FTS_NS):
                    errorCount += 1
                    let message = entry.fts_errno == 0
                        ? "Métadonnées indisponibles"
                        : String(cString: strerror(entry.fts_errno))
                    try finalizeDirectories(
                        deeperThan: Int(entry.fts_level),
                        directories: &directories,
                        scanID: scanID,
                        writer: writer
                    )
                    if directories.last?.path == path {
                        directories[directories.count - 1].readError = message
                        try finalizeDirectory(path: path, directories: &directories, scanID: scanID, writer: writer)
                    } else {
                        try finalizeDirectories(
                            atOrDeeperThan: Int(entry.fts_level),
                            directories: &directories,
                            scanID: scanID,
                            writer: writer
                        )
                        itemCount += 1
                        let name = Self.name(for: path, rootPath: rootURL.path, volumeName: record.volumeName)
                        try writer.insert(
                            StorageEntry(
                                scanID: scanID,
                                path: path,
                                parentPath: entry.fts_level == 0 ? nil : Self.parentPath(of: path),
                                name: name,
                                kind: .directory,
                                logicalSize: 0,
                                allocatedSize: 0,
                                modificationDate: nil,
                                isPackage: Self.isPackage(path: path),
                                isHidden: name.hasPrefix("."),
                                readError: message,
                                previousAllocatedSize: nil
                            )
                        )
                        if !directories.isEmpty {
                            directories[directories.count - 1].hasRecordedChild = true
                        }
                    }

                default:
                    itemCount += 1
                    let metadata = Self.metadata(from: entry.fts_statp)
                    bytesSeen += metadata.allocatedSize
                    if !directories.isEmpty {
                        directories[directories.count - 1].logicalSize += metadata.logicalSize
                        directories[directories.count - 1].allocatedSize += metadata.allocatedSize
                    }

                    if metadata.logicalSize >= minimumRecordedFileSize || metadata.allocatedSize >= minimumRecordedFileSize {
                        let name = Self.name(for: path, rootPath: rootURL.path, volumeName: record.volumeName)
                        try writer.insert(
                            StorageEntry(
                                scanID: scanID,
                                path: path,
                                parentPath: Self.parentPath(of: path),
                                name: name,
                                kind: Self.kind(for: info),
                                logicalSize: metadata.logicalSize,
                                allocatedSize: metadata.allocatedSize,
                                modificationDate: metadata.modificationDate,
                                isPackage: false,
                                isHidden: name.hasPrefix("."),
                                readError: nil,
                                previousAllocatedSize: nil
                            )
                        )
                        if !directories.isEmpty {
                            directories[directories.count - 1].hasRecordedChild = true
                        }
                    }
                }

                if eventCount.isMultiple(of: 2_000) {
                    progress(
                        ScanProgress(
                            currentPath: path,
                            itemCount: itemCount,
                            bytesSeen: bytesSeen,
                            errorCount: errorCount
                        )
                    )
                }
            }

            while let directory = directories.last {
                try finalizeDirectory(path: directory.path, directories: &directories, scanID: scanID, writer: writer)
            }
            try writer.finish(
                scanID: scanID,
                status: .completed,
                itemCount: itemCount,
                errorCount: errorCount,
                excludedCloudCount: excludedCloudCount
            )
            progress(ScanProgress(currentPath: rootURL.path, itemCount: itemCount, bytesSeen: bytesSeen, errorCount: errorCount))
            return scanID
        } catch is CancellationError {
            // A partial snapshot cannot be compared reliably and used to consume
            // several gigabytes. The open transaction makes cancellation cheap.
            writer.rollback()
            throw CancellationError()
        } catch {
            writer.rollback()
            throw error
        }
    }

    private func finalizeDirectory(
        path: String,
        directories: inout [PendingDirectory],
        scanID: UUID,
        writer: ScanWriter
    ) throws {
        guard let index = directories.lastIndex(where: { $0.path == path }) else { return }
        while directories.count > index {
            let directory = directories.removeLast()
            let shouldRecord = directory.parentPath == nil
                || directory.readError != nil
                || directory.hasRecordedChild
                || directory.logicalSize >= minimumRecordedFileSize
                || directory.allocatedSize >= minimumRecordedFileSize
            if shouldRecord {
                try writer.insert(
                    StorageEntry(
                        scanID: scanID,
                        path: directory.path,
                        parentPath: directory.parentPath,
                        name: directory.name,
                        kind: .directory,
                        logicalSize: directory.logicalSize,
                        allocatedSize: directory.allocatedSize,
                        modificationDate: directory.modificationDate,
                        isPackage: directory.isPackage,
                        isHidden: directory.isHidden,
                        readError: directory.readError,
                        previousAllocatedSize: nil
                    )
                )
            }
            if !directories.isEmpty {
                directories[directories.count - 1].logicalSize += directory.logicalSize
                directories[directories.count - 1].allocatedSize += directory.allocatedSize
                if shouldRecord {
                    directories[directories.count - 1].hasRecordedChild = true
                }
            }
        }
    }

    private func finalizeDirectories(
        atOrDeeperThan level: Int,
        directories: inout [PendingDirectory],
        scanID: UUID,
        writer: ScanWriter
    ) throws {
        while let directory = directories.last, directory.level >= level {
            try finalizeDirectory(path: directory.path, directories: &directories, scanID: scanID, writer: writer)
        }
    }

    private func finalizeDirectories(
        deeperThan level: Int,
        directories: inout [PendingDirectory],
        scanID: UUID,
        writer: ScanWriter
    ) throws {
        while let directory = directories.last, directory.level > level {
            try finalizeDirectory(path: directory.path, directories: &directories, scanID: scanID, writer: writer)
        }
    }

    private static func canonicalURL(for url: URL) -> URL {
        guard let resolvedPath = realpath(url.path, nil) else {
            return url.standardizedFileURL
        }
        defer { free(resolvedPath) }
        return URL(fileURLWithPath: String(cString: resolvedPath), isDirectory: true)
    }

    private static func parentPath(of path: String) -> String {
        (path as NSString).deletingLastPathComponent
    }

    private static func name(for path: String, rootPath: String, volumeName: String) -> String {
        path == rootPath ? volumeName : (path as NSString).lastPathComponent
    }

    private static func isPackage(path: String) -> Bool {
        let packageExtensions: Set<String> = [
            "app", "bundle", "framework", "plugin", "appex", "photoslibrary", "xcodeproj", "xcworkspace"
        ]
        return packageExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    private static func cloudProviderName(for path: String) -> String? {
        let marker = "/Library/CloudStorage/"
        guard let markerRange = path.range(of: marker) else { return nil }
        let provider = String(path[markerRange.upperBound...])
        guard !provider.isEmpty, !provider.contains("/") else { return nil }
        return provider
    }

    private static func kind(for info: UInt16) -> StorageEntry.Kind {
        switch info {
        case UInt16(FTS_SL), UInt16(FTS_SLNONE): .symbolicLink
        case UInt16(FTS_F): .file
        default: .other
        }
    }

    private static func metadata(from statPointer: UnsafeMutablePointer<stat>?) -> (
        logicalSize: Int64,
        allocatedSize: Int64,
        modificationDate: Date?
    ) {
        guard let statPointer else { return (0, 0, nil) }
        let value = statPointer.pointee
        let logicalSize = max(0, Int64(value.st_size))
        let allocatedSize = max(0, Int64(value.st_blocks) * 512)
        let seconds = TimeInterval(value.st_mtimespec.tv_sec)
        let nanoseconds = TimeInterval(value.st_mtimespec.tv_nsec) / 1_000_000_000
        return (logicalSize, allocatedSize, Date(timeIntervalSince1970: seconds + nanoseconds))
    }
}
