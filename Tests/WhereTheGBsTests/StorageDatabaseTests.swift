import CSQLite
import Foundation
import XCTest
@testable import WhereTheGBs

final class StorageDatabaseTests: XCTestCase {
    private var temporary: URL!
    private var url: URL { temporary.appendingPathComponent("history.sqlite") }

    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporary)
    }

    func testSchema2HistoryIsMigratedWithoutPrivateDetails() throws {
        let kept = UUID()
        try rawExecute("""
        CREATE TABLE scans (
            id TEXT PRIMARY KEY, started_at REAL NOT NULL, finished_at REAL,
            root_path TEXT NOT NULL, volume_name TEXT NOT NULL,
            total_capacity INTEGER NOT NULL DEFAULT 0, free_space INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL, item_count INTEGER NOT NULL DEFAULT 0,
            error_count INTEGER NOT NULL DEFAULT 0, excluded_cloud_count INTEGER NOT NULL DEFAULT 0,
            included_cloud_providers TEXT NOT NULL DEFAULT '', full_disk_access INTEGER NOT NULL DEFAULT 0,
            engine_version INTEGER NOT NULL DEFAULT 1
        );
        CREATE TABLE entries (
            scan_id TEXT NOT NULL REFERENCES scans(id) ON DELETE CASCADE,
            path TEXT NOT NULL, parent_path TEXT, name TEXT NOT NULL, kind TEXT NOT NULL,
            logical_size INTEGER NOT NULL DEFAULT 0, allocated_size INTEGER NOT NULL DEFAULT 0,
            modified_at REAL, is_package INTEGER NOT NULL DEFAULT 0, is_hidden INTEGER NOT NULL DEFAULT 0,
            read_error TEXT, PRIMARY KEY (scan_id, path)
        );
        CREATE INDEX entries_parent_idx ON entries(scan_id, parent_path, allocated_size DESC);
        INSERT INTO scans VALUES ('\(kept.uuidString)', 100, 200, '/R', 'Disque', 1000, 400, 'completed', 5, 0, 0, '', 1, 2);
        INSERT INTO scans VALUES ('\(UUID().uuidString)', 50, 60, '/R', 'Disque', 1000, 500, 'completed', 5, 0, 0, '', 1, 1);
        INSERT INTO entries VALUES
            ('\(kept.uuidString)', '/R', NULL, 'Disque', 'directory', 600, 600, NULL, 0, 0, NULL),
            ('\(kept.uuidString)', '/R/Users', '/R', 'Users', 'directory', 600, 600, NULL, 0, 0, NULL),
            ('\(kept.uuidString)', '/R/Users/alex', '/R/Users', 'alex', 'directory', 600, 600, NULL, 0, 0, NULL),
            ('\(kept.uuidString)', '/R/Users/alex/Library', '/R/Users/alex', 'Library', 'directory', 600, 600, NULL, 0, 0, NULL),
            ('\(kept.uuidString)', '/R/Users/alex/Library/Messages', '/R/Users/alex/Library', 'Messages', 'directory', 500, 500, NULL, 0, 0, NULL),
            ('\(kept.uuidString)', '/R/Users/alex/Library/Messages/secret.jpg', '/R/Users/alex/Library/Messages', 'secret.jpg', 'file', 500, 500, 10, 0, 0, NULL);
        """)

        let database = try StorageDatabase(url: url)
        let scans = try database.scans()
        XCTAssertEqual(scans.map(\.id), [kept], "Scans from the first engine stay discarded")
        XCTAssertEqual(scans.first?.engineVersion, 2)
        XCTAssertEqual(scans.first?.minimumRecordedSize, 8 * 1_024 * 1_024)
        XCTAssertFalse(scans.first?.usesCurrentEngine ?? true)

        let root = try XCTUnwrap(database.children(scanID: kept, parentPath: nil, comparedWith: nil).first)
        XCTAssertEqual(root.name, "Disque")
        XCTAssertEqual(root.allocatedSize, 600)
        let messages = try XCTUnwrap(database.children(scanID: kept, parentPath: "/R/Users/alex/Library", comparedWith: nil).first)
        XCTAssertEqual(messages.allocatedSize, 500)
        XCTAssertTrue(try database.children(scanID: kept, parentPath: messages.path, comparedWith: nil).isEmpty)
        XCTAssertEqual(try rawInteger("SELECT count(*) FROM paths WHERE path LIKE '%secret%';"), 0)
        XCTAssertEqual(try rawInteger("SELECT count(*) FROM sqlite_master WHERE name LIKE 'legacy_%';"), 0)
    }

    func testDeletingAScanReleasesItsSpace() throws {
        let database = try StorageDatabase(url: url)
        let first = try addScan(to: database, paths: (0..<2_000).map { "/R/first-\($0)" })
        let second = try addScan(to: database, paths: ["/R/shared"])
        let sizeBefore = try fileSize(url)

        try database.deleteScan(id: first)

        XCTAssertEqual(try database.scans().map(\.id), [second])
        XCTAssertEqual(try rawInteger("SELECT count(*) FROM paths;"), 2, "Only the remaining scan’s paths are kept")
        XCTAssertEqual(try rawInteger("PRAGMA freelist_count;"), 0)
        XCTAssertLessThan(try fileSize(url), sizeBefore)
        XCTAssertEqual(try fileSize(URL(fileURLWithPath: url.path + "-wal")), 0)
    }

    func testMaintenanceEmptiesTheWriteAheadLog() throws {
        let database = try StorageDatabase(url: url)
        _ = try addScan(to: database, paths: (0..<2_000).map { "/R/item-\($0)" })

        try database.performMaintenance()

        XCTAssertEqual(try fileSize(URL(fileURLWithPath: url.path + "-wal")), 0)
    }

    func testHistoryIsReadableByTheAccountOnly() throws {
        _ = try StorageDatabase(url: url)
        let permissions = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int)
        XCTAssertEqual(permissions & 0o077, 0)
    }

    func testExportContainsAllSelectedEntriesAndMetadata() throws {
        let database = try StorageDatabase(url: url)
        let first = try addScan(to: database, paths: ["/R/écrit \"test\"\n.json"])
        let second = try addScan(to: database, paths: (0..<700).map { "/R/item-\($0)" })
        _ = try addScan(to: database, paths: ["/R/not-exported"])
        let destination = temporary.appendingPathComponent("export.json")
        try database.exportJSON(to: destination, scanIDs: [second, first], selectedScanID: second, referenceScanID: first)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: destination)) as? [String: Any])
        let metadata = try XCTUnwrap(json["metadata"] as? [String: Any])
        XCTAssertEqual(metadata["sizeUnit"] as? String, "bytes")
        XCTAssertEqual(metadata["referenceScanID"] as? String, first.uuidString)
        let scans = try XCTUnwrap(json["scans"] as? [[String: Any]])
        XCTAssertEqual(scans.count, 2)
        let entries = try XCTUnwrap(scans[0]["entries"] as? [[String: Any]])
        XCTAssertEqual(entries.count, 701)
        XCTAssertEqual(entries.first?["allocatedSize"] as? Int, 1)
        let record = try XCTUnwrap(scans[0]["record"] as? [String: Any])
        XCTAssertEqual(record["minimumRecordedSize"] as? Int64, DiskScanner.defaultMinimumRecordedFileSize)
        XCTAssertNotNil(ISO8601DateFormatter().date(from: try XCTUnwrap(record["startedAt"] as? String)))
        let previousEntries = try XCTUnwrap(scans[1]["entries"] as? [[String: Any]])
        XCTAssertEqual(previousEntries.last?["path"] as? String, "/R/écrit \"test\"\n.json")
        let permissions = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: destination.path)[.posixPermissions] as? Int)
        XCTAssertEqual(permissions & 0o077, 0)
    }

    func testFailedExportPreservesExistingDestinationAndCleansTemporaryFile() throws {
        let database = try StorageDatabase(url: url)
        let id = try addScan(to: database, paths: [])
        let record = try XCTUnwrap(database.scans().first)
        let destination = temporary.appendingPathComponent("export.json")
        let original = Data("existing file".utf8)
        try original.write(to: destination)
        XCTAssertThrowsError(try ScanExport.write(to: destination, scans: [record], selectedScanID: id, referenceScanID: nil) { _, _ in
            throw CocoaError(.fileReadUnknown)
        })
        XCTAssertEqual(try Data(contentsOf: destination), original)
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: temporary.path).contains { $0.hasSuffix(".tmp") })
        XCTAssertThrowsError(try database.exportJSON(to: destination, scanIDs: [UUID()], selectedScanID: nil, referenceScanID: nil))
        XCTAssertEqual(try Data(contentsOf: destination), original)
        try database.exportJSON(to: destination, scanIDs: [id], selectedScanID: id, referenceScanID: nil)
        XCTAssertNoThrow(try JSONSerialization.jsonObject(with: Data(contentsOf: destination)))
    }

    func testOpeningWhileAScanHoldsTheLockDoesNotFail() throws {
        let database = try StorageDatabase(url: url)
        _ = try addScan(to: database, paths: ["/R/a"])
        let lock = try XCTUnwrap(ScanLock.tryAcquire(in: temporary))
        let running = UUID()
        let writer = try database.createWriter()
        try writer.begin(record(running))

        let other = try StorageDatabase(url: url)
        XCTAssertEqual(try other.scans().count, 1, "The running scan stays invisible until it commits")

        try writer.finish(scanID: running, status: .completed, itemCount: 0, errorCount: 0, excludedCloudCount: 0)
        lock.release()
        XCTAssertTrue(try StorageDatabase(url: url).scans().contains { $0.id == running })
    }

    func testDeleteIsRefusedDuringAScan() throws {
        let database = try StorageDatabase(url: url)
        let id = try addScan(to: database, paths: ["/R/a"])
        let lock = try XCTUnwrap(ScanLock.tryAcquire(in: temporary))
        XCTAssertThrowsError(try database.deleteScan(id: id)) { error in
            guard case DatabaseError.scanInProgress = error else { return XCTFail("\(error)") }
        }
        XCTAssertEqual(try database.scans().map(\.id), [id])
        XCTAssertNoThrow(try database.performMaintenance(), "Maintenance is skipped, not failed")
        lock.release()
    }

    func testReadOnlyOpeningReportsMissingAndOutdatedHistory() throws {
        XCTAssertThrowsError(try StorageDatabase(url: url, mode: .readOnly)) { error in
            guard case DatabaseError.missing = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Read-only opening never creates the history")

        try rawExecute("CREATE TABLE scans (id TEXT PRIMARY KEY, started_at REAL NOT NULL);")
        XCTAssertThrowsError(try StorageDatabase(url: url, mode: .readOnly)) { error in
            guard case DatabaseError.outdatedSchema = error else { return XCTFail("\(error)") }
        }
        try FileManager.default.removeItem(at: url)

        let id = try addScan(to: StorageDatabase(url: url), paths: ["/R/a"])
        let modified = try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
        let reader = try StorageDatabase(url: url, mode: .readOnly)
        XCTAssertEqual(try reader.scans().map(\.id), [id])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date, modified)
    }

    func testDirectionFilterAppliesBeforeTheLimit() throws {
        let database = try StorageDatabase(url: url)
        let before = try addSizedScan(to: database, sizes: ["/R/a": 900, "/R/b": 800, "/R/c": 700, "/R/up": 10], startedAt: 100)
        let after = try addSizedScan(to: database, sizes: ["/R/a": 100, "/R/b": 100, "/R/c": 100, "/R/up": 60], startedAt: 200)

        let all = try database.largestChanges(currentScanID: after, previousScanID: before, limit: 3)
        XCTAssertFalse(all.contains { $0.path == "/R/up" })
        let increases = try database.largestChanges(currentScanID: after, previousScanID: before, limit: 3, direction: .increases)
        XCTAssertEqual(increases.map(\.path), ["/R/up"])
        let decreases = try database.largestChanges(currentScanID: after, previousScanID: before, limit: 10, direction: .decreases)
        XCTAssertTrue(decreases.allSatisfy { $0.delta < 0 })
        XCTAssertTrue(decreases.contains { $0.path == "/R" })
    }

    func testEntryReturnsTheFolderItself() throws {
        let database = try StorageDatabase(url: url)
        let before = try addSizedScan(to: database, sizes: ["/R/a": 900], startedAt: 100)
        let after = try addSizedScan(to: database, sizes: ["/R/a": 100], startedAt: 200)
        let folder = try XCTUnwrap(database.entry(scanID: after, path: "/R/a", comparedWith: before))
        XCTAssertEqual(folder.allocatedSize, 100)
        XCTAssertEqual(folder.previousAllocatedSize, 900)
        XCTAssertEqual(folder.parentPath, "/R")
        XCTAssertEqual(try database.entry(scanID: after, path: "/R", comparedWith: nil)?.name, "Disque")
        XCTAssertNil(try database.entry(scanID: after, path: "/R/missing", comparedWith: nil))
    }

    private func record(_ id: UUID, startedAt: Date = Date()) -> ScanRecord {
        ScanRecord(
            id: id, startedAt: startedAt, finishedAt: nil, rootPath: "/R", volumeName: "Disque",
            totalCapacity: 1_000, freeSpace: 500, status: .running, itemCount: 0, errorCount: 0,
            excludedCloudCount: 0, includedCloudProviders: [], hadFullDiskAccess: true
        )
    }

    private func addSizedScan(to database: StorageDatabase, sizes: [String: Int64], startedAt: TimeInterval) throws -> UUID {
        let id = UUID()
        let writer = try database.createWriter()
        try writer.begin(record(id, startedAt: Date(timeIntervalSince1970: startedAt)))
        let total = sizes.values.reduce(0, +)
        try writer.insert(StorageEntry(
            scanID: id, path: "/R", parentPath: nil, name: "Disque", kind: .directory,
            logicalSize: total, allocatedSize: total, modificationDate: nil,
            isPackage: false, isHidden: false, readError: nil, previousAllocatedSize: nil
        ))
        for (path, size) in sizes {
            try writer.insert(StorageEntry(
                scanID: id, path: path, parentPath: "/R", name: (path as NSString).lastPathComponent, kind: .directory,
                logicalSize: size, allocatedSize: size, modificationDate: nil,
                isPackage: false, isHidden: false, readError: nil, previousAllocatedSize: nil
            ))
        }
        try writer.finish(scanID: id, status: .completed, itemCount: sizes.count, errorCount: 0, excludedCloudCount: 0)
        return id
    }

    private func addScan(to database: StorageDatabase, paths: [String]) throws -> UUID {
        let id = UUID()
        let writer = try database.createWriter()
        try writer.begin(ScanRecord(
            id: id, startedAt: Date(), finishedAt: nil, rootPath: "/R", volumeName: "Disque",
            totalCapacity: 1_000, freeSpace: 500, status: .running, itemCount: 0, errorCount: 0,
            excludedCloudCount: 0, includedCloudProviders: [], hadFullDiskAccess: true
        ))
        try writer.insert(entry(id, path: "/R", parent: nil))
        for path in paths {
            try writer.insert(entry(id, path: path, parent: "/R"))
        }
        try writer.finish(scanID: id, status: .completed, itemCount: paths.count, errorCount: 0, excludedCloudCount: 0)
        return id
    }

    private func entry(_ scanID: UUID, path: String, parent: String?) -> StorageEntry {
        StorageEntry(
            scanID: scanID, path: path, parentPath: parent, name: (path as NSString).lastPathComponent,
            kind: .directory, logicalSize: 1, allocatedSize: 1, modificationDate: nil,
            isPackage: false, isHidden: false, readError: nil, previousAllocatedSize: nil
        )
    }

    private func fileSize(_ url: URL) throws -> Int {
        guard FileManager.default.fileExists(atPath: url.path) else { return 0 }
        return try XCTUnwrap(FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int)
    }

    private func withRawConnection<T>(_ body: (OpaquePointer?) throws -> T) throws -> T {
        var connection: OpaquePointer?
        guard sqlite3_open(url.path, &connection) == SQLITE_OK else {
            throw DatabaseError.open(String(cString: sqlite3_errmsg(connection)))
        }
        defer { sqlite3_close(connection) }
        return try body(connection)
    }

    private func rawExecute(_ sql: String) throws {
        try withRawConnection { connection in
            var error: UnsafeMutablePointer<CChar>?
            guard sqlite3_exec(connection, sql, nil, nil, &error) == SQLITE_OK else {
                defer { sqlite3_free(error) }
                throw DatabaseError.execution(error.map { String(cString: $0) } ?? "")
            }
        }
    }

    private func rawInteger(_ sql: String) throws -> Int64 {
        try withRawConnection { connection in
            var statement: OpaquePointer?
            guard sqlite3_prepare_v2(connection, sql, -1, &statement, nil) == SQLITE_OK else {
                throw DatabaseError.statement(String(cString: sqlite3_errmsg(connection)))
            }
            defer { sqlite3_finalize(statement) }
            guard sqlite3_step(statement) == SQLITE_ROW else { return 0 }
            return sqlite3_column_int64(statement, 0)
        }
    }
}
