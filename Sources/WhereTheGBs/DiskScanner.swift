import Darwin
import Foundation

/// Walks a volume and writes one scan. The walk blocks on file system calls for
/// minutes, so it runs on its own thread instead of Swift's cooperative pool.
final class DiskScanner: @unchecked Sendable {
    /// Version 3: hard links counted once, private folders summarized, decimal 8 MB threshold.
    static let engineVersion = 3
    static let defaultMinimumRecordedFileSize: Int64 = 8_000_000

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
        /// False inside a private folder or when the path cannot be stored faithfully.
        let isRecordable: Bool
        /// False for private folders: their size is kept, their content is not listed.
        let recordsChildren: Bool
        var readError: String?
        var hasRecordedChild: Bool = false
        var logicalSize: Int64 = 0
        var allocatedSize: Int64 = 0
    }

    private final class CancellationFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false

        var isCancelled: Bool {
            lock.lock()
            defer { lock.unlock() }
            return cancelled
        }

        func cancel() {
            lock.lock()
            cancelled = true
            lock.unlock()
        }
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
        rootURL: URL = DiskScanner.defaultRootURL,
        options: Options = .withoutClouds,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) async throws -> UUID {
        let flag = CancellationFlag()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let thread = Thread { [self] in
                    continuation.resume(with: Result {
                        try performScan(rootURL: rootURL, options: options, isCancelled: { flag.isCancelled }, progress: progress)
                    })
                }
                thread.name = "Where The GBs scan"
                thread.qualityOfService = .userInitiated
                thread.start()
            }
        } onCancel: {
            flag.cancel()
        }
    }

    private func performScan(
        rootURL requestedRootURL: URL,
        options: Options,
        isCancelled: () -> Bool,
        progress: (ScanProgress) -> Void
    ) throws -> UUID {
        // Listing a cloud folder that is not downloaded would ask its provider to
        // fetch it. With this policy, such files report their local size (often
        // zero) and such folders report an error instead of being materialized.
        _ = setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)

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
            hadFullDiskAccess: options.hasFullDiskAccess,
            engineVersion: Self.engineVersion,
            minimumRecordedSize: minimumRecordedFileSize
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
        var hardLinkedInodes = Set<UInt64>()
        var itemCount = 0
        var eventCount = 0
        var errorCount = 0
        var excludedCloudCount = 0
        var bytesSeen: Int64 = 0

        do {
            while let pointer = fts_read(stream) {
                if isCancelled() { throw CancellationError() }
                eventCount += 1
                let entry = pointer.pointee
                let info = entry.fts_info
                // A name that is not valid UTF-8 cannot be stored and found again:
                // it is counted in its folder but never recorded on its own.
                let validPath = String(validatingUTF8: entry.fts_path)
                let path = validPath ?? String(cString: entry.fts_path)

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
                let parentRecordsChildren = directories.last?.recordsChildren ?? true
                let isRecordable = parentRecordsChildren && validPath != nil

                switch info {
                case UInt16(FTS_D):
                    itemCount += 1
                    if let providerName = Self.cloudProviderName(for: path),
                       !options.includedCloudProviders.contains(providerName) {
                        guard fts_set(stream, pointer, FTS_SKIP) == 0 else {
                            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                        }
                        excludedCloudCount += 1
                        if isRecordable {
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
                                    readError: String(localized: "Excluded from this scan by the cloud storage selection."),
                                    previousAllocatedSize: nil
                                )
                            )
                            markRecordedChild(in: &directories)
                        }
                        continue
                    }
                    let metadata = Self.metadata(from: entry.fts_statp)
                    let name = Self.name(for: path, rootPath: rootURL.path, volumeName: record.volumeName)
                    let isRoot = entry.fts_level == 0
                    directories.append(
                        PendingDirectory(
                            path: path,
                            parentPath: isRoot ? nil : Self.parentPath(of: path),
                            name: name,
                            level: Int(entry.fts_level),
                            modificationDate: metadata.modificationDate,
                            isPackage: Self.isPackage(path: path),
                            isHidden: name.hasPrefix("."),
                            isRecordable: isRoot || isRecordable,
                            recordsChildren: (isRoot || isRecordable) && !PrivacyRules.isPrivateRoot(path),
                            readError: nil
                        )
                    )

                case UInt16(FTS_DP):
                    try finalizeDirectory(path: path, directories: &directories, scanID: scanID, writer: writer)

                case UInt16(FTS_DNR), UInt16(FTS_ERR), UInt16(FTS_NS):
                    let isDatalessFolder = entry.fts_errno == EDEADLK
                    if !isDatalessFolder { errorCount += 1 }
                    let message = isDatalessFolder
                        ? String(localized: "Cloud content not downloaded: not browsed, to avoid downloading it.")
                        : entry.fts_errno == 0
                            ? String(localized: "Metadata unavailable")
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
                        // Recomputed after closing deeper directories above.
                        let isRecordable = (directories.last?.recordsChildren ?? true) && validPath != nil
                        guard isRecordable else { break }
                        let name = Self.name(for: path, rootPath: rootURL.path, volumeName: record.volumeName)
                        try writer.insert(
                            StorageEntry(
                                scanID: scanID,
                                path: path,
                                parentPath: entry.fts_level == 0 ? nil : Self.parentPath(of: path),
                                name: name,
                                // Without metadata the type is unknown: never offer to expand it.
                                kind: info == UInt16(FTS_DNR) ? .directory : .other,
                                logicalSize: 0,
                                allocatedSize: 0,
                                modificationDate: nil,
                                isPackage: false,
                                isHidden: name.hasPrefix("."),
                                readError: message,
                                previousAllocatedSize: nil
                            )
                        )
                        markRecordedChild(in: &directories)
                    }

                default:
                    itemCount += 1
                    var metadata = Self.metadata(from: entry.fts_statp)
                    // Every name of a hard-linked file points to the same blocks.
                    if let statPointer = entry.fts_statp,
                       statPointer.pointee.st_nlink > 1,
                       statPointer.pointee.st_mode & S_IFMT != S_IFDIR,
                       !hardLinkedInodes.insert(statPointer.pointee.st_ino).inserted {
                        metadata.logicalSize = 0
                        metadata.allocatedSize = 0
                    }
                    bytesSeen += metadata.allocatedSize
                    if !directories.isEmpty {
                        directories[directories.count - 1].logicalSize += metadata.logicalSize
                        directories[directories.count - 1].allocatedSize += metadata.allocatedSize
                    }

                    let isLarge = metadata.logicalSize >= minimumRecordedFileSize
                        || metadata.allocatedSize >= minimumRecordedFileSize
                    if isRecordable, isLarge {
                        let name = Self.name(for: path, rootPath: rootURL.path, volumeName: record.volumeName)
                        let kind = Self.kind(for: info)
                        try writer.insert(
                            StorageEntry(
                                scanID: scanID,
                                path: path,
                                parentPath: Self.parentPath(of: path),
                                name: name,
                                kind: kind,
                                logicalSize: metadata.logicalSize,
                                allocatedSize: metadata.allocatedSize,
                                modificationDate: metadata.modificationDate,
                                isPackage: false,
                                isHidden: name.hasPrefix("."),
                                readError: nil,
                                previousAllocatedSize: nil,
                                sharedSize: kind == .file
                                    ? Self.sharedCloneSize(path: path, allocatedSize: metadata.allocatedSize)
                                    : 0
                            )
                        )
                        markRecordedChild(in: &directories)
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

    private func markRecordedChild(in directories: inout [PendingDirectory]) {
        if !directories.isEmpty {
            directories[directories.count - 1].hasRecordedChild = true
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
            let shouldRecord = directory.isRecordable && (
                directory.parentPath == nil
                    || directory.readError != nil
                    || directory.hasRecordedChild
                    || directory.logicalSize >= minimumRecordedFileSize
                    || directory.allocatedSize >= minimumRecordedFileSize
            )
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

    /// Bytes of an APFS file that are also referenced by a clone, such as a copy
    /// made with Finder’s Duplicate. Only queried for recorded files: one extra call each.
    static func sharedCloneSize(path: String, allocatedSize: Int64) -> Int64 {
        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        request.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        var buffer = [UInt8](repeating: 0, count: 64)
        let privateSize = buffer.withUnsafeMutableBytes { raw -> Int64? in
            let options = UInt32(FSOPT_ATTR_CMN_EXTENDED | FSOPT_NOFOLLOW)
            guard getattrlist(path, &request, raw.baseAddress, raw.count, options) == 0 else { return nil }
            let returned = raw.load(fromByteOffset: MemoryLayout<UInt32>.size, as: attribute_set_t.self)
            guard returned.forkattr & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) != 0 else { return nil }
            return raw.loadUnaligned(
                fromByteOffset: MemoryLayout<UInt32>.size + MemoryLayout<attribute_set_t>.size,
                as: Int64.self
            )
        }
        guard let privateSize else { return 0 }
        return min(allocatedSize, max(0, allocatedSize - privateSize))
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
