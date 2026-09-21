import Darwin
import Foundation

actor DiskScanner {
    private struct PendingDirectory {
        let path: String
        let parentPath: String?
        let name: String
        let level: Int
        let modificationDate: Date?
        let isPackage: Bool
        let isHidden: Bool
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
    private let fileManager: FileManager

    init(database: StorageDatabase, fileManager: FileManager = .default) {
        self.database = database
        self.fileManager = fileManager
    }

    func scan(
        rootURL requestedRootURL: URL = DiskScanner.defaultRootURL,
        progress: @escaping @Sendable (ScanProgress) -> Void
    ) throws -> UUID {
        // FileManager can canonicalize /var to /private/var while enumerating.
        // Keeping one canonical form makes parent/child relationships reliable.
        let rootURL = Self.canonicalURL(for: requestedRootURL)
        let rootValues = try rootURL.resourceValues(forKeys: [
            .volumeNameKey,
            .volumeTotalCapacityKey,
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeIdentifierKey,
            .contentModificationDateKey,
            .isHiddenKey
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
            errorCount: 0
        )
        let writer = try database.createWriter()
        try writer.begin(record)

        var itemCount = 0
        var visitedCount = 0
        var errorCount = 0
        var bytesSeen: Int64 = 0
        let rootVolumeID = rootValues.volumeIdentifier.map { String(describing: $0) }
        var stack: [PendingDirectory] = [
            PendingDirectory(
                path: rootURL.path,
                parentPath: nil,
                name: rootValues.volumeName ?? rootURL.lastPathComponent,
                level: 0,
                modificationDate: rootValues.contentModificationDate,
                isPackage: false,
                isHidden: rootValues.isHidden ?? false
            )
        ]

        let keys: [URLResourceKey] = [
            .isDirectoryKey,
            .isRegularFileKey,
            .isSymbolicLinkKey,
            .isPackageKey,
            .isHiddenKey,
            .fileSizeKey,
            .fileAllocatedSizeKey,
            .totalFileAllocatedSizeKey,
            .contentModificationDateKey,
            .volumeIdentifierKey
        ]

        var reportedErrors: [String: String] = [:]
        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: keys,
            options: [],
            errorHandler: { url, error in
                reportedErrors[url.path] = error.localizedDescription
                errorCount += 1
                return true
            }
        ) else {
            writer.rollback()
            throw CocoaError(.fileReadUnknown)
        }

        do {
            while let item = enumerator.nextObject() as? URL {
                try Task.checkCancellation()
                visitedCount += 1
                let level = enumerator.level
                try finalizeDirectories(
                    throughLevel: level,
                    stack: &stack,
                    scanID: scanID,
                    writer: writer,
                    itemCount: &itemCount
                )

                do {
                    let values = try item.resourceValues(forKeys: Set(keys))
                    let kind: StorageEntry.Kind
                    if values.isDirectory == true {
                        kind = .directory
                    } else if values.isSymbolicLink == true {
                        kind = .symbolicLink
                    } else if values.isRegularFile == true {
                        kind = .file
                    } else {
                        kind = .other
                    }

                    if kind == .directory {
                        let itemVolumeID = values.volumeIdentifier.map { String(describing: $0) }
                        if let rootVolumeID, let itemVolumeID, itemVolumeID != rootVolumeID {
                            enumerator.skipDescendants()
                            continue
                        }
                        if item.path == rootURL.appendingPathComponent("Volumes").path {
                            enumerator.skipDescendants()
                            continue
                        }
                        stack.append(
                            PendingDirectory(
                                path: item.path,
                                parentPath: item.deletingLastPathComponent().path,
                                name: item.lastPathComponent,
                                level: level,
                                modificationDate: values.contentModificationDate,
                                isPackage: values.isPackage ?? false,
                                isHidden: values.isHidden ?? false
                            )
                        )
                    } else {
                        let logical = Int64(values.fileSize ?? 0)
                        let allocated = Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? values.fileSize ?? 0)
                        try writer.insert(
                            StorageEntry(
                                scanID: scanID,
                                path: item.path,
                                parentPath: item.deletingLastPathComponent().path,
                                name: item.lastPathComponent,
                                kind: kind,
                                logicalSize: logical,
                                allocatedSize: allocated,
                                modificationDate: values.contentModificationDate,
                                isPackage: values.isPackage ?? false,
                                isHidden: values.isHidden ?? false,
                                readError: reportedErrors.removeValue(forKey: item.path),
                                previousAllocatedSize: nil
                            )
                        )
                        itemCount += 1
                        bytesSeen += allocated
                        if !stack.isEmpty {
                            stack[stack.count - 1].logicalSize += logical
                            stack[stack.count - 1].allocatedSize += allocated
                        }
                    }
                } catch {
                    errorCount += 1
                    reportedErrors[item.path] = error.localizedDescription
                    if item.hasDirectoryPath {
                        enumerator.skipDescendants()
                    }
                }

                if visitedCount.isMultiple(of: 250) {
                    progress(
                        ScanProgress(
                            currentPath: item.path,
                            itemCount: itemCount,
                            bytesSeen: bytesSeen,
                            errorCount: errorCount
                        )
                    )
                }
            }

            try finalizeDirectories(
                throughLevel: Int.min,
                stack: &stack,
                scanID: scanID,
                writer: writer,
                itemCount: &itemCount
            )
            try writer.finish(scanID: scanID, status: .completed, itemCount: itemCount, errorCount: errorCount)
            progress(ScanProgress(currentPath: rootURL.path, itemCount: itemCount, bytesSeen: bytesSeen, errorCount: errorCount))
            return scanID
        } catch is CancellationError {
            try? finalizeDirectories(
                throughLevel: Int.min,
                stack: &stack,
                scanID: scanID,
                writer: writer,
                itemCount: &itemCount
            )
            try writer.finish(scanID: scanID, status: .cancelled, itemCount: itemCount, errorCount: errorCount)
            throw CancellationError()
        } catch {
            writer.rollback()
            throw error
        }
    }

    private static func canonicalURL(for url: URL) -> URL {
        guard let resolvedPath = realpath(url.path, nil) else {
            return url.standardizedFileURL
        }
        defer { free(resolvedPath) }
        return URL(fileURLWithPath: String(cString: resolvedPath), isDirectory: true)
    }

    private func finalizeDirectories(
        throughLevel nextLevel: Int,
        stack: inout [PendingDirectory],
        scanID: UUID,
        writer: ScanWriter,
        itemCount: inout Int
    ) throws {
        while let directory = stack.last, directory.level >= nextLevel {
            _ = stack.removeLast()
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
                    readError: nil,
                    previousAllocatedSize: nil
                )
            )
            itemCount += 1
            if !stack.isEmpty {
                stack[stack.count - 1].logicalSize += directory.logicalSize
                stack[stack.count - 1].allocatedSize += directory.allocatedSize
            }
        }
    }
}
