import CSQLite
import Foundation

enum DatabaseError: LocalizedError {
    case open(String)
    case statement(String)
    case execution(String)

    var errorDescription: String? {
        switch self {
        case .open(let message): "Impossible d’ouvrir l’historique : \(message)"
        case .statement(let message): "Requête SQLite invalide : \(message)"
        case .execution(let message): "Erreur SQLite : \(message)"
        }
    }
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

final class StorageDatabase: @unchecked Sendable {
    static func defaultURL() throws -> URL {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let directory = base.appendingPathComponent("Where The GBs", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("history.sqlite")
    }

    let url: URL
    private let queue = DispatchQueue(label: "app.wherethegbs.database")
    private var connection: OpaquePointer?

    init(url: URL) throws {
        self.url = url
        connection = try Self.openConnection(at: url)
        try queue.sync {
            try Self.configure(connection)
            try Self.migrate(connection)
            try Self.removeIncompleteScans(connection)
        }
    }

    deinit {
        sqlite3_close(connection)
    }

    func createWriter() throws -> ScanWriter {
        try ScanWriter(url: url)
    }

    func scans() throws -> [ScanRecord] {
        try queue.sync {
            let sql = """
            SELECT id, started_at, finished_at, root_path, volume_name,
                   total_capacity, free_space, status, item_count, error_count,
                   excluded_cloud_count, included_cloud_providers, full_disk_access
            FROM scans
            ORDER BY started_at DESC;
            """
            let statement = try Self.prepare(connection, sql)
            defer { sqlite3_finalize(statement) }
            var result: [ScanRecord] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                guard let id = UUID(uuidString: Self.text(statement, 0)) else { continue }
                result.append(
                    ScanRecord(
                        id: id,
                        startedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 1)),
                        finishedAt: sqlite3_column_type(statement, 2) == SQLITE_NULL
                            ? nil
                            : Date(timeIntervalSince1970: sqlite3_column_double(statement, 2)),
                        rootPath: Self.text(statement, 3),
                        volumeName: Self.text(statement, 4),
                        totalCapacity: sqlite3_column_int64(statement, 5),
                        freeSpace: sqlite3_column_int64(statement, 6),
                        status: ScanRecord.Status(rawValue: Self.text(statement, 7)) ?? .failed,
                        itemCount: Int(sqlite3_column_int64(statement, 8)),
                        errorCount: Int(sqlite3_column_int64(statement, 9)),
                        excludedCloudCount: Int(sqlite3_column_int64(statement, 10)),
                        includedCloudProviders: Self.text(statement, 11)
                            .split(separator: "\n")
                            .map(String.init),
                        hadFullDiskAccess: sqlite3_column_int(statement, 12) != 0
                    )
                )
            }
            return result
        }
    }

    func children(scanID: UUID, parentPath: String?, comparedWith previousScanID: UUID?) throws -> [StorageEntry] {
        try queue.sync {
            let parentClause = parentPath == nil ? "e.parent_path IS NULL" : "e.parent_path = ?"
            let previousJoin = previousScanID == nil
                ? "LEFT JOIN entries p ON 0"
                : "LEFT JOIN entries p ON p.scan_id = ? AND p.path = e.path"
            let sql = """
            SELECT e.path, e.parent_path, e.name, e.kind, e.logical_size,
                   e.allocated_size, e.modified_at, e.is_package, e.is_hidden,
                   e.read_error, p.allocated_size
            FROM entries e
            \(previousJoin)
            WHERE e.scan_id = ? AND \(parentClause)
            ORDER BY e.allocated_size DESC, e.name COLLATE NOCASE ASC;
            """
            let statement = try Self.prepare(connection, sql)
            defer { sqlite3_finalize(statement) }
            var index: Int32 = 1
            if let previousScanID {
                Self.bind(previousScanID.uuidString, to: statement, at: index)
                index += 1
            }
            Self.bind(scanID.uuidString, to: statement, at: index)
            index += 1
            if let parentPath {
                Self.bind(parentPath, to: statement, at: index)
            }

            var result: [StorageEntry] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                result.append(Self.entry(from: statement, scanID: scanID))
            }
            return result
        }
    }

    func largestChanges(currentScanID: UUID, previousScanID: UUID, limit: Int = 500) throws -> [StorageChange] {
        try queue.sync {
            let sql = """
            WITH paths AS (
                SELECT path FROM entries WHERE scan_id = ?
                UNION
                SELECT path FROM entries WHERE scan_id = ?
            )
            SELECT paths.path,
                   COALESCE(c.name, p.name),
                   COALESCE(c.kind, p.kind),
                   COALESCE(c.allocated_size, 0),
                   COALESCE(p.allocated_size, 0),
                   CASE
                     WHEN p.path IS NULL THEN 'added'
                     WHEN c.path IS NULL THEN 'removed'
                     ELSE 'changed'
                   END AS state
            FROM paths
            LEFT JOIN entries c ON c.scan_id = ? AND c.path = paths.path
            LEFT JOIN entries p ON p.scan_id = ? AND p.path = paths.path
            WHERE COALESCE(c.allocated_size, 0) != COALESCE(p.allocated_size, 0)
            ORDER BY ABS(COALESCE(c.allocated_size, 0) - COALESCE(p.allocated_size, 0)) DESC
            LIMIT ?;
            """
            let statement = try Self.prepare(connection, sql)
            defer { sqlite3_finalize(statement) }
            Self.bind(currentScanID.uuidString, to: statement, at: 1)
            Self.bind(previousScanID.uuidString, to: statement, at: 2)
            Self.bind(currentScanID.uuidString, to: statement, at: 3)
            Self.bind(previousScanID.uuidString, to: statement, at: 4)
            sqlite3_bind_int(statement, 5, Int32(limit))

            var result: [StorageChange] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                result.append(
                    StorageChange(
                        path: Self.text(statement, 0),
                        name: Self.text(statement, 1),
                        kind: StorageEntry.Kind(rawValue: Self.text(statement, 2)) ?? .other,
                        currentSize: sqlite3_column_int64(statement, 3),
                        previousSize: sqlite3_column_int64(statement, 4),
                        state: StorageChange.State(rawValue: Self.text(statement, 5)) ?? .changed
                    )
                )
            }
            return result
        }
    }

    func deleteScan(id: UUID) throws {
        try queue.sync {
            let statement = try Self.prepare(connection, "DELETE FROM scans WHERE id = ?;")
            defer { sqlite3_finalize(statement) }
            Self.bind(id.uuidString, to: statement, at: 1)
            guard sqlite3_step(statement) == SQLITE_DONE else {
                throw DatabaseError.execution(Self.errorMessage(connection))
            }
        }
    }

    fileprivate static func openConnection(at url: URL) throws -> OpaquePointer? {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(
            url.path,
            &database,
            SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX,
            nil
        )
        guard result == SQLITE_OK else {
            let message = errorMessage(database)
            sqlite3_close(database)
            throw DatabaseError.open(message)
        }
        return database
    }

    fileprivate static func configure(_ database: OpaquePointer?) throws {
        try execute(database, "PRAGMA journal_mode = WAL;")
        try execute(database, "PRAGMA foreign_keys = ON;")
        try execute(database, "PRAGMA synchronous = NORMAL;")
        sqlite3_busy_timeout(database, 5_000)
    }

    private static func migrate(_ database: OpaquePointer?) throws {
        try execute(database, """
        CREATE TABLE IF NOT EXISTS scans (
            id TEXT PRIMARY KEY,
            started_at REAL NOT NULL,
            finished_at REAL,
            root_path TEXT NOT NULL,
            volume_name TEXT NOT NULL,
            total_capacity INTEGER NOT NULL DEFAULT 0,
            free_space INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL,
            item_count INTEGER NOT NULL DEFAULT 0,
            error_count INTEGER NOT NULL DEFAULT 0,
            excluded_cloud_count INTEGER NOT NULL DEFAULT 0,
            included_cloud_providers TEXT NOT NULL DEFAULT '',
            full_disk_access INTEGER NOT NULL DEFAULT 0,
            engine_version INTEGER NOT NULL DEFAULT 1
        );

        CREATE TABLE IF NOT EXISTS entries (
            scan_id TEXT NOT NULL REFERENCES scans(id) ON DELETE CASCADE,
            path TEXT NOT NULL,
            parent_path TEXT,
            name TEXT NOT NULL,
            kind TEXT NOT NULL,
            logical_size INTEGER NOT NULL DEFAULT 0,
            allocated_size INTEGER NOT NULL DEFAULT 0,
            modified_at REAL,
            is_package INTEGER NOT NULL DEFAULT 0,
            is_hidden INTEGER NOT NULL DEFAULT 0,
            read_error TEXT,
            PRIMARY KEY (scan_id, path)
        );

        CREATE INDEX IF NOT EXISTS entries_parent_idx
        ON entries(scan_id, parent_path, allocated_size DESC);
        """)
        if try !hasColumn("excluded_cloud_count", in: "scans", database: database) {
            try execute(database, "ALTER TABLE scans ADD COLUMN excluded_cloud_count INTEGER NOT NULL DEFAULT 0;")
        }
        if try !hasColumn("included_cloud_providers", in: "scans", database: database) {
            try execute(database, "ALTER TABLE scans ADD COLUMN included_cloud_providers TEXT NOT NULL DEFAULT '';")
        }
        if try !hasColumn("engine_version", in: "scans", database: database) {
            try execute(database, "ALTER TABLE scans ADD COLUMN engine_version INTEGER NOT NULL DEFAULT 1;")
        }
        if try !hasColumn("full_disk_access", in: "scans", database: database) {
            try execute(database, "ALTER TABLE scans ADD COLUMN full_disk_access INTEGER NOT NULL DEFAULT 0;")
        }
    }

    private static func hasColumn(_ column: String, in table: String, database: OpaquePointer?) throws -> Bool {
        let statement = try prepare(database, "PRAGMA table_info(\(table));")
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if text(statement, 1) == column { return true }
        }
        return false
    }

    private static func removeIncompleteScans(_ database: OpaquePointer?) throws {
        try execute(database, "DELETE FROM scans WHERE status != 'completed' OR engine_version < 2;")
        guard sqlite3_changes(database) > 0 else { return }
        try execute(database, "PRAGMA wal_checkpoint(TRUNCATE);")
        try execute(database, "VACUUM;")
    }

    fileprivate static func execute(_ database: OpaquePointer?, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? errorMessage(database)
            sqlite3_free(error)
            throw DatabaseError.execution(message)
        }
    }

    fileprivate static func prepare(_ database: OpaquePointer?, _ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.statement(errorMessage(database))
        }
        return statement
    }

    fileprivate static func bind(_ value: String, to statement: OpaquePointer?, at index: Int32) {
        sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
    }

    fileprivate static func text(_ statement: OpaquePointer?, _ index: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: pointer)
    }

    fileprivate static func errorMessage(_ database: OpaquePointer?) -> String {
        guard let database, let pointer = sqlite3_errmsg(database) else { return "Erreur inconnue" }
        return String(cString: pointer)
    }

    private static func entry(from statement: OpaquePointer?, scanID: UUID) -> StorageEntry {
        StorageEntry(
            scanID: scanID,
            path: text(statement, 0),
            parentPath: sqlite3_column_type(statement, 1) == SQLITE_NULL ? nil : text(statement, 1),
            name: text(statement, 2),
            kind: StorageEntry.Kind(rawValue: text(statement, 3)) ?? .other,
            logicalSize: sqlite3_column_int64(statement, 4),
            allocatedSize: sqlite3_column_int64(statement, 5),
            modificationDate: sqlite3_column_type(statement, 6) == SQLITE_NULL
                ? nil
                : Date(timeIntervalSince1970: sqlite3_column_double(statement, 6)),
            isPackage: sqlite3_column_int(statement, 7) != 0,
            isHidden: sqlite3_column_int(statement, 8) != 0,
            readError: sqlite3_column_type(statement, 9) == SQLITE_NULL ? nil : text(statement, 9),
            previousAllocatedSize: sqlite3_column_type(statement, 10) == SQLITE_NULL
                ? nil
                : sqlite3_column_int64(statement, 10)
        )
    }
}

final class ScanWriter {
    private var connection: OpaquePointer?
    private var entryStatement: OpaquePointer?
    private var isFinished = false

    init(url: URL) throws {
        connection = try StorageDatabase.openConnection(at: url)
        try StorageDatabase.configure(connection)
        entryStatement = try StorageDatabase.prepare(connection, """
        INSERT OR REPLACE INTO entries(
            scan_id, path, parent_path, name, kind, logical_size, allocated_size,
            modified_at, is_package, is_hidden, read_error
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """)
    }

    deinit {
        sqlite3_finalize(entryStatement)
        sqlite3_close(connection)
    }

    func begin(_ scan: ScanRecord) throws {
        try StorageDatabase.execute(connection, "BEGIN IMMEDIATE TRANSACTION;")
        let statement = try StorageDatabase.prepare(connection, """
        INSERT INTO scans(
            id, started_at, finished_at, root_path, volume_name, total_capacity,
            free_space, status, item_count, error_count, excluded_cloud_count,
            included_cloud_providers, full_disk_access, engine_version
        ) VALUES (?, ?, NULL, ?, ?, ?, ?, ?, 0, 0, 0, ?, ?, 2);
        """)
        defer { sqlite3_finalize(statement) }
        StorageDatabase.bind(scan.id.uuidString, to: statement, at: 1)
        sqlite3_bind_double(statement, 2, scan.startedAt.timeIntervalSince1970)
        StorageDatabase.bind(scan.rootPath, to: statement, at: 3)
        StorageDatabase.bind(scan.volumeName, to: statement, at: 4)
        sqlite3_bind_int64(statement, 5, scan.totalCapacity)
        sqlite3_bind_int64(statement, 6, scan.freeSpace)
        StorageDatabase.bind(scan.status.rawValue, to: statement, at: 7)
        StorageDatabase.bind(scan.includedCloudProviders.joined(separator: "\n"), to: statement, at: 8)
        sqlite3_bind_int(statement, 9, scan.hadFullDiskAccess ? 1 : 0)
        try step(statement)
    }

    func insert(_ entry: StorageEntry) throws {
        guard let statement = entryStatement else { return }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        StorageDatabase.bind(entry.scanID.uuidString, to: statement, at: 1)
        StorageDatabase.bind(entry.path, to: statement, at: 2)
        if let parentPath = entry.parentPath {
            StorageDatabase.bind(parentPath, to: statement, at: 3)
        } else {
            sqlite3_bind_null(statement, 3)
        }
        StorageDatabase.bind(entry.name, to: statement, at: 4)
        StorageDatabase.bind(entry.kind.rawValue, to: statement, at: 5)
        sqlite3_bind_int64(statement, 6, entry.logicalSize)
        sqlite3_bind_int64(statement, 7, entry.allocatedSize)
        if let modificationDate = entry.modificationDate {
            sqlite3_bind_double(statement, 8, modificationDate.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(statement, 8)
        }
        sqlite3_bind_int(statement, 9, entry.isPackage ? 1 : 0)
        sqlite3_bind_int(statement, 10, entry.isHidden ? 1 : 0)
        if let readError = entry.readError {
            StorageDatabase.bind(readError, to: statement, at: 11)
        } else {
            sqlite3_bind_null(statement, 11)
        }
        try step(statement)
    }

    func finish(
        scanID: UUID,
        status: ScanRecord.Status,
        itemCount: Int,
        errorCount: Int,
        excludedCloudCount: Int
    ) throws {
        guard !isFinished else { return }
        let statement = try StorageDatabase.prepare(connection, """
        UPDATE scans
        SET finished_at = ?, status = ?, item_count = ?, error_count = ?, excluded_cloud_count = ?
        WHERE id = ?;
        """)
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_double(statement, 1, Date().timeIntervalSince1970)
        StorageDatabase.bind(status.rawValue, to: statement, at: 2)
        sqlite3_bind_int64(statement, 3, Int64(itemCount))
        sqlite3_bind_int64(statement, 4, Int64(errorCount))
        sqlite3_bind_int64(statement, 5, Int64(excludedCloudCount))
        StorageDatabase.bind(scanID.uuidString, to: statement, at: 6)
        try step(statement)
        try StorageDatabase.execute(connection, "COMMIT;")
        isFinished = true
    }

    func rollback() {
        guard !isFinished else { return }
        try? StorageDatabase.execute(connection, "ROLLBACK;")
        isFinished = true
    }

    private func step(_ statement: OpaquePointer?) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.execution(StorageDatabase.errorMessage(connection))
        }
    }
}
