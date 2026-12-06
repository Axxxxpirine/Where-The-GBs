import CSQLite
import Darwin
import Foundation

enum DatabaseError: LocalizedError {
    case open(String)
    case statement(String)
    case execution(String)
    case missing
    case outdatedSchema
    case scanInProgress

    var errorDescription: String? {
        switch self {
        case .missing: String(localized: "No history yet: run a first scan.")
        case .outdatedSchema: String(localized: "The history uses an older format. Open the new version of Where The GBs? once to update it.")
        case .scanInProgress: String(localized: "A scan is in progress. Try again when it has finished.")
        case .open(let message): String(localized: "Could not open the history: \(message)")
        case .statement(let message): String(localized: "Invalid SQLite statement: \(message)")
        case .execution(let message): String(localized: "SQLite error: \(message)")
        }
    }
}

enum ChangeDirection: String, Sendable {
    case all
    case increases
    case decreases
}

private let sqliteTransient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Schema 3 stores each path once in `paths`, shared by every scan, and refers to
/// scans and paths by integer keys. Schema 2 repeated the scan UUID and full paths
/// in each row and in both indexes, which cost about 870 bytes per recorded item.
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
        // The history lists files from protected locations: keep it private to the account.
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        return directory.appendingPathComponent("history.sqlite")
    }

    let url: URL
    private let queue = DispatchQueue(label: "app.wherethegbs.database")
    private var connection: OpaquePointer?

    enum Mode {
        case readWrite
        /// For the MCP server: never creates, migrates or cleans the history.
        case readOnly
    }

    private var lockDirectory: URL { url.deletingLastPathComponent() }

    init(url: URL, mode: Mode = .readWrite) throws {
        self.url = url
        switch mode {
        case .readWrite:
            try Self.restrictPermissions(of: url)
            connection = try Self.openConnection(at: url)
            // A scan holds one write transaction from start to end, possibly in another
            // process: writing now would wait, then fail with "database is locked".
            let lock = try ScanLock.tryAcquire(in: lockDirectory)
            try queue.sync {
                if let lock {
                    defer { lock.release() }
                    try Self.configure(connection)
                    try Self.migrate(connection)
                    try Self.removeIncompleteScans(connection)
                } else {
                    sqlite3_busy_timeout(connection, 5_000)
                    try Self.execute(connection, "PRAGMA foreign_keys = ON;")
                }
            }
        case .readOnly:
            guard FileManager.default.fileExists(atPath: url.path) else { throw DatabaseError.missing }
            connection = try Self.openConnection(at: url, flags: SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX)
            sqlite3_busy_timeout(connection, 5_000)
            try queue.sync {
                guard try Self.tableExists("paths", database: connection),
                      try Self.hasColumn("key", in: "scans", database: connection) else {
                    throw DatabaseError.outdatedSchema
                }
            }
        }
    }

    deinit {
        sqlite3_close(connection)
    }

    func createWriter() throws -> ScanWriter {
        try ScanWriter(url: url)
    }

    func scans() throws -> [ScanRecord] {
        try queue.sync { try readScans() }
    }

    private func readScans() throws -> [ScanRecord] {
        let sql = """
        SELECT id, started_at, finished_at, root_path, volume_name,
               total_capacity, free_space, status, item_count, error_count,
               excluded_cloud_count, included_cloud_providers, full_disk_access,
               engine_version, minimum_recorded_size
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
                    hadFullDiskAccess: sqlite3_column_int(statement, 12) != 0,
                    engineVersion: Int(sqlite3_column_int64(statement, 13)),
                    minimumRecordedSize: sqlite3_column_int64(statement, 14)
                )
            )
        }
        return result
    }

    func children(scanID: UUID, parentPath: String?, comparedWith previousScanID: UUID?) throws -> [StorageEntry] {
        try queue.sync {
            let parentClause = parentPath == nil
                ? "e.parent_id IS NULL"
                : "e.parent_id = (SELECT id FROM paths WHERE path = ?3)"
            let sql = """
            SELECT p.path, e.kind, e.logical_size, e.allocated_size, e.shared_size,
                   e.modified_at, e.is_package, e.is_hidden, e.read_error,
                   prev.allocated_size, s.volume_name
            FROM scans s
            JOIN entries e ON e.scan_key = s.key
            JOIN paths p ON p.id = e.path_id
            LEFT JOIN entries prev
                ON prev.scan_key = (SELECT key FROM scans WHERE id = ?2)
               AND prev.path_id = e.path_id
            WHERE s.id = ?1 AND \(parentClause)
            ORDER BY e.allocated_size DESC, p.path COLLATE NOCASE ASC;
            """
            let statement = try Self.prepare(connection, sql)
            defer { sqlite3_finalize(statement) }
            Self.bind(scanID.uuidString, to: statement, at: 1)
            Self.bind(previousScanID?.uuidString, to: statement, at: 2)
            if let parentPath {
                Self.bind(parentPath, to: statement, at: 3)
            }

            var result: [StorageEntry] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let path = Self.text(statement, 0)
                result.append(
                    StorageEntry(
                        scanID: scanID,
                        path: path,
                        parentPath: parentPath,
                        name: parentPath == nil ? Self.text(statement, 10) : Self.lastComponent(of: path),
                        kind: StorageEntry.Kind(rawValue: Self.text(statement, 1)) ?? .other,
                        logicalSize: sqlite3_column_int64(statement, 2),
                        allocatedSize: sqlite3_column_int64(statement, 3),
                        modificationDate: Self.date(statement, 5),
                        isPackage: sqlite3_column_int(statement, 6) != 0,
                        isHidden: sqlite3_column_int(statement, 7) != 0,
                        readError: Self.optionalText(statement, 8),
                        previousAllocatedSize: sqlite3_column_type(statement, 9) == SQLITE_NULL
                            ? nil
                            : sqlite3_column_int64(statement, 9),
                        sharedSize: sqlite3_column_int64(statement, 4)
                    )
                )
            }
            return result
        }
    }

    /// The recorded row of one path, compared with a reference scan when given.
    func entry(scanID: UUID, path: String, comparedWith previousScanID: UUID?) throws -> StorageEntry? {
        try queue.sync {
            let sql = """
            SELECT e.kind, e.logical_size, e.allocated_size, e.shared_size,
                   e.modified_at, e.is_package, e.is_hidden, e.read_error,
                   prev.allocated_size, s.volume_name, parent.path
            FROM scans s
            JOIN paths p ON p.path = ?3
            JOIN entries e ON e.scan_key = s.key AND e.path_id = p.id
            LEFT JOIN paths parent ON parent.id = e.parent_id
            LEFT JOIN entries prev
                ON prev.scan_key = (SELECT key FROM scans WHERE id = ?2)
               AND prev.path_id = e.path_id
            WHERE s.id = ?1;
            """
            let statement = try Self.prepare(connection, sql)
            defer { sqlite3_finalize(statement) }
            Self.bind(scanID.uuidString, to: statement, at: 1)
            Self.bind(previousScanID?.uuidString, to: statement, at: 2)
            Self.bind(path, to: statement, at: 3)
            guard sqlite3_step(statement) == SQLITE_ROW else { return nil }
            let parentPath = Self.optionalText(statement, 10)
            return StorageEntry(
                scanID: scanID,
                path: path,
                parentPath: parentPath,
                name: parentPath == nil ? Self.text(statement, 9) : Self.lastComponent(of: path),
                kind: StorageEntry.Kind(rawValue: Self.text(statement, 0)) ?? .other,
                logicalSize: sqlite3_column_int64(statement, 1),
                allocatedSize: sqlite3_column_int64(statement, 2),
                modificationDate: Self.date(statement, 4),
                isPackage: sqlite3_column_int(statement, 5) != 0,
                isHidden: sqlite3_column_int(statement, 6) != 0,
                readError: Self.optionalText(statement, 7),
                previousAllocatedSize: sqlite3_column_type(statement, 8) == SQLITE_NULL
                    ? nil
                    : sqlite3_column_int64(statement, 8),
                sharedSize: sqlite3_column_int64(statement, 3)
            )
        }
    }

    /// Children recorded in the reference scan but absent from the current one.
    func removedChildren(scanID: UUID, parentPath: String, previousScanID: UUID) throws -> [StorageEntry] {
        try queue.sync {
            let sql = """
            SELECT p.path, prev.kind, prev.allocated_size, prev.modified_at,
                   prev.is_package, prev.is_hidden
            FROM entries prev
            JOIN paths p ON p.id = prev.path_id
            WHERE prev.scan_key = (SELECT key FROM scans WHERE id = ?2)
              AND prev.parent_id = (SELECT id FROM paths WHERE path = ?3)
              AND NOT EXISTS (
                  SELECT 1 FROM entries c
                  WHERE c.scan_key = (SELECT key FROM scans WHERE id = ?1)
                    AND c.path_id = prev.path_id
              )
            ORDER BY prev.allocated_size DESC;
            """
            let statement = try Self.prepare(connection, sql)
            defer { sqlite3_finalize(statement) }
            Self.bind(scanID.uuidString, to: statement, at: 1)
            Self.bind(previousScanID.uuidString, to: statement, at: 2)
            Self.bind(parentPath, to: statement, at: 3)

            var result: [StorageEntry] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let path = Self.text(statement, 0)
                result.append(
                    StorageEntry(
                        scanID: scanID,
                        path: path,
                        parentPath: parentPath,
                        name: Self.lastComponent(of: path),
                        kind: StorageEntry.Kind(rawValue: Self.text(statement, 1)) ?? .other,
                        logicalSize: 0,
                        allocatedSize: 0,
                        modificationDate: Self.date(statement, 3),
                        isPackage: sqlite3_column_int(statement, 4) != 0,
                        isHidden: sqlite3_column_int(statement, 5) != 0,
                        readError: nil,
                        previousAllocatedSize: sqlite3_column_int64(statement, 2),
                        isRemoved: true
                    )
                )
            }
            return result
        }
    }

    func largestChanges(
        currentScanID: UUID,
        previousScanID: UUID,
        limit: Int = 500,
        direction: ChangeDirection = .all
    ) throws -> [StorageChange] {
        // Filtered before the limit: otherwise large decreases would hide every increase.
        let directionClause = switch direction {
        case .all: ""
        case .increases: "AND COALESCE(c.allocated_size, 0) > COALESCE(pv.allocated_size, 0)"
        case .decreases: "AND COALESCE(c.allocated_size, 0) < COALESCE(pv.allocated_size, 0)"
        }
        return try queue.sync {
            let sql = """
            WITH cur(key) AS (SELECT key FROM scans WHERE id = ?1),
                 prv(key) AS (SELECT key FROM scans WHERE id = ?2),
                 ids(path_id) AS (
                     SELECT path_id FROM entries WHERE scan_key = (SELECT key FROM cur)
                     UNION
                     SELECT path_id FROM entries WHERE scan_key = (SELECT key FROM prv)
                 )
            SELECT p.path,
                   CASE WHEN c.path_id IS NOT NULL THEN c.parent_id IS NULL ELSE pv.parent_id IS NULL END,
                   COALESCE(c.kind, pv.kind),
                   COALESCE(c.allocated_size, 0),
                   COALESCE(pv.allocated_size, 0),
                   CASE
                     WHEN pv.path_id IS NULL THEN 'added'
                     WHEN c.path_id IS NULL THEN 'removed'
                     ELSE 'changed'
                   END,
                   COALESCE(c.shared_size, 0),
                   (SELECT volume_name FROM scans WHERE id = ?1)
            FROM ids
            JOIN paths p ON p.id = ids.path_id
            LEFT JOIN entries c ON c.scan_key = (SELECT key FROM cur) AND c.path_id = ids.path_id
            LEFT JOIN entries pv ON pv.scan_key = (SELECT key FROM prv) AND pv.path_id = ids.path_id
            WHERE COALESCE(c.allocated_size, 0) != COALESCE(pv.allocated_size, 0)
              \(directionClause)
            ORDER BY ABS(COALESCE(c.allocated_size, 0) - COALESCE(pv.allocated_size, 0)) DESC
            LIMIT ?3;
            """
            let statement = try Self.prepare(connection, sql)
            defer { sqlite3_finalize(statement) }
            Self.bind(currentScanID.uuidString, to: statement, at: 1)
            Self.bind(previousScanID.uuidString, to: statement, at: 2)
            sqlite3_bind_int(statement, 3, Int32(limit))

            var result: [StorageChange] = []
            while sqlite3_step(statement) == SQLITE_ROW {
                let path = Self.text(statement, 0)
                let isRoot = sqlite3_column_int(statement, 1) != 0
                result.append(
                    StorageChange(
                        path: path,
                        name: isRoot ? Self.text(statement, 7) : Self.lastComponent(of: path),
                        kind: StorageEntry.Kind(rawValue: Self.text(statement, 2)) ?? .other,
                        currentSize: sqlite3_column_int64(statement, 3),
                        previousSize: sqlite3_column_int64(statement, 4),
                        state: StorageChange.State(rawValue: Self.text(statement, 5)) ?? .changed,
                        sharedSize: sqlite3_column_int64(statement, 6)
                    )
                )
            }
            return result
        }
    }

    /// Deletes a scan, forgets the paths no other scan uses and returns the space to the disk.
    func deleteScan(id: UUID) throws {
        guard let lock = try ScanLock.tryAcquire(in: lockDirectory) else { throw DatabaseError.scanInProgress }
        defer { lock.release() }
        try queue.sync {
            try Self.execute(connection, "BEGIN IMMEDIATE TRANSACTION;")
            do {
                let statement = try Self.prepare(connection, "DELETE FROM scans WHERE id = ?;")
                defer { sqlite3_finalize(statement) }
                Self.bind(id.uuidString, to: statement, at: 1)
                guard sqlite3_step(statement) == SQLITE_DONE else {
                    throw DatabaseError.execution(Self.errorMessage(connection))
                }
                try Self.execute(connection, "DELETE FROM paths WHERE id NOT IN (SELECT path_id FROM entries);")
                try Self.execute(connection, "COMMIT;")
            } catch {
                try? Self.execute(connection, "ROLLBACK;")
                throw error
            }
            try Self.compact(connection)
        }
    }

    /// Reclaims free pages when they are worth it and empties the write-ahead log,
    /// which otherwise keeps the size of the largest scan on disk.
    func performMaintenance() throws {
        // During a scan, maintenance waits for the next pass.
        guard let lock = try ScanLock.tryAcquire(in: lockDirectory) else { return }
        defer { lock.release() }
        try queue.sync {
            let freeBytes = try Self.integer(connection, "PRAGMA freelist_count;")
                * Self.integer(connection, "PRAGMA page_size;")
            if freeBytes > 4 * 1_024 * 1_024 {
                try Self.compact(connection)
            } else {
                try Self.execute(connection, "PRAGMA wal_checkpoint(TRUNCATE);")
            }
        }
    }

    /// Database and journals are readable by the account only. SQLite gives its
    /// journal files the permissions of the database file.
    private static func restrictPermissions(of url: URL) throws {
        let path = url.path
        if !FileManager.default.fileExists(atPath: path) {
            guard FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw DatabaseError.open(String(localized: "Could not create \(path)"))
            }
        }
        for candidate in [path, path + "-wal", path + "-shm"] where FileManager.default.fileExists(atPath: candidate) {
            chmod(candidate, 0o600)
        }
    }

    fileprivate static func openConnection(
        at url: URL,
        flags: Int32 = SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX
    ) throws -> OpaquePointer? {
        var database: OpaquePointer?
        let result = sqlite3_open_v2(url.path, &database, flags, nil)
        guard result == SQLITE_OK else {
            let message = errorMessage(database)
            sqlite3_close(database)
            throw DatabaseError.open(message)
        }
        return database
    }

    fileprivate static func configure(_ database: OpaquePointer?) throws {
        sqlite3_busy_timeout(database, 5_000)
        try execute(database, "PRAGMA journal_mode = WAL;")
        try execute(database, "PRAGMA foreign_keys = ON;")
        try execute(database, "PRAGMA synchronous = NORMAL;")
        try execute(database, "PRAGMA journal_size_limit = 8388608;")
    }

    private static let schema = """
    CREATE TABLE IF NOT EXISTS scans (
        key INTEGER PRIMARY KEY,
        id TEXT NOT NULL UNIQUE,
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
        engine_version INTEGER NOT NULL,
        minimum_recorded_size INTEGER NOT NULL
    );

    CREATE TABLE IF NOT EXISTS paths (
        id INTEGER PRIMARY KEY,
        path TEXT NOT NULL UNIQUE
    );

    CREATE TABLE IF NOT EXISTS entries (
        scan_key INTEGER NOT NULL REFERENCES scans(key) ON DELETE CASCADE,
        path_id INTEGER NOT NULL,
        parent_id INTEGER,
        kind TEXT NOT NULL,
        logical_size INTEGER NOT NULL DEFAULT 0,
        allocated_size INTEGER NOT NULL DEFAULT 0,
        shared_size INTEGER NOT NULL DEFAULT 0,
        modified_at REAL,
        is_package INTEGER NOT NULL DEFAULT 0,
        is_hidden INTEGER NOT NULL DEFAULT 0,
        read_error TEXT,
        PRIMARY KEY (scan_key, path_id)
    ) WITHOUT ROWID;

    CREATE INDEX IF NOT EXISTS entries_parent_idx
    ON entries(scan_key, parent_id, allocated_size DESC);
    """

    private static func migrate(_ database: OpaquePointer?) throws {
        if try tableExists("scans", database: database), try !hasColumn("key", in: "scans", database: database) {
            try addLegacyColumns(database)
            try migrateFromSchema2(database)
        }
        try execute(database, schema)
    }

    private static func addLegacyColumns(_ database: OpaquePointer?) throws {
        let columns = [
            ("excluded_cloud_count", "INTEGER NOT NULL DEFAULT 0"),
            ("included_cloud_providers", "TEXT NOT NULL DEFAULT ''"),
            ("engine_version", "INTEGER NOT NULL DEFAULT 1"),
            ("full_disk_access", "INTEGER NOT NULL DEFAULT 0")
        ]
        for (column, definition) in columns where try !hasColumn(column, in: "scans", database: database) {
            try execute(database, "ALTER TABLE scans ADD COLUMN \(column) \(definition);")
        }
    }

    /// Copies completed schema-2 scans into schema 3. They keep engine version 2 and the
    /// 8 MiB threshold of that engine, and drop the details below private folders.
    private static func migrateFromSchema2(_ database: OpaquePointer?) throws {
        try execute(database, "BEGIN IMMEDIATE TRANSACTION;")
        do {
            try execute(database, """
            DROP INDEX IF EXISTS entries_parent_idx;
            ALTER TABLE entries RENAME TO legacy_entries;
            ALTER TABLE scans RENAME TO legacy_scans;
            """)
            try execute(database, schema)
            try execute(database, """
            INSERT INTO scans(
                id, started_at, finished_at, root_path, volume_name, total_capacity,
                free_space, status, item_count, error_count, excluded_cloud_count,
                included_cloud_providers, full_disk_access, engine_version, minimum_recorded_size
            )
            SELECT id, started_at, finished_at, root_path, volume_name, total_capacity,
                   free_space, status, item_count, error_count, excluded_cloud_count,
                   included_cloud_providers, full_disk_access, engine_version, 8388608
            FROM legacy_scans
            WHERE status = 'completed' AND engine_version >= 2
            ORDER BY started_at;

            INSERT OR IGNORE INTO paths(path)
            SELECT e.path FROM legacy_entries e JOIN scans s ON s.id = e.scan_id;

            INSERT INTO entries(
                scan_key, path_id, parent_id, kind, logical_size, allocated_size,
                shared_size, modified_at, is_package, is_hidden, read_error
            )
            SELECT s.key, p.id, parent.id, e.kind, e.logical_size, e.allocated_size,
                   0, e.modified_at, e.is_package, e.is_hidden, e.read_error
            FROM legacy_entries e
            JOIN scans s ON s.id = e.scan_id
            JOIN paths p ON p.path = e.path
            LEFT JOIN paths parent ON parent.path = e.parent_path
            WHERE e.parent_path IS NULL OR parent.id IS NOT NULL;

            DROP TABLE legacy_entries;
            DROP TABLE legacy_scans;
            """)
            try purgePrivateDetails(database)
            try execute(database, "COMMIT;")
        } catch {
            try? execute(database, "ROLLBACK;")
            throw error
        }
    }

    private static func purgePrivateDetails(_ database: OpaquePointer?) throws {
        let statement = try prepare(database, "SELECT id, path FROM paths;")
        var privateIDs: [Int64] = []
        while sqlite3_step(statement) == SQLITE_ROW {
            if PrivacyRules.isInsidePrivateRoot(text(statement, 1)) {
                privateIDs.append(sqlite3_column_int64(statement, 0))
            }
        }
        sqlite3_finalize(statement)
        guard !privateIDs.isEmpty else { return }

        try execute(database, "CREATE TEMP TABLE private_paths(id INTEGER PRIMARY KEY);")
        let insert = try prepare(database, "INSERT INTO private_paths(id) VALUES (?);")
        defer { sqlite3_finalize(insert) }
        for id in privateIDs {
            sqlite3_reset(insert)
            sqlite3_bind_int64(insert, 1, id)
            guard sqlite3_step(insert) == SQLITE_DONE else {
                throw DatabaseError.execution(errorMessage(database))
            }
        }
        try execute(database, """
        DELETE FROM entries WHERE path_id IN (SELECT id FROM private_paths);
        DELETE FROM paths WHERE id IN (SELECT id FROM private_paths);
        DROP TABLE private_paths;
        """)
    }

    private static func tableExists(_ table: String, database: OpaquePointer?) throws -> Bool {
        let statement = try prepare(database, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ?;")
        defer { sqlite3_finalize(statement) }
        bind(table, to: statement, at: 1)
        return sqlite3_step(statement) == SQLITE_ROW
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
        try execute(database, "DELETE FROM scans WHERE status != 'completed';")
    }

    private static func compact(_ database: OpaquePointer?) throws {
        try execute(database, "VACUUM;")
        try execute(database, "PRAGMA wal_checkpoint(TRUNCATE);")
    }

    fileprivate static func execute(_ database: OpaquePointer?, _ sql: String) throws {
        var error: UnsafeMutablePointer<CChar>?
        guard sqlite3_exec(database, sql, nil, nil, &error) == SQLITE_OK else {
            let message = error.map { String(cString: $0) } ?? errorMessage(database)
            sqlite3_free(error)
            throw DatabaseError.execution(message)
        }
    }

    private static func integer(_ database: OpaquePointer?, _ sql: String) throws -> Int64 {
        let statement = try prepare(database, sql)
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW else {
            throw DatabaseError.execution(errorMessage(database))
        }
        return sqlite3_column_int64(statement, 0)
    }

    fileprivate static func prepare(_ database: OpaquePointer?, _ sql: String) throws -> OpaquePointer? {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else {
            throw DatabaseError.statement(errorMessage(database))
        }
        return statement
    }

    fileprivate static func bind(_ value: String?, to statement: OpaquePointer?, at index: Int32) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, sqliteTransient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    fileprivate static func text(_ statement: OpaquePointer?, _ index: Int32) -> String {
        guard let pointer = sqlite3_column_text(statement, index) else { return "" }
        return String(cString: pointer)
    }

    private static func optionalText(_ statement: OpaquePointer?, _ index: Int32) -> String? {
        sqlite3_column_type(statement, index) == SQLITE_NULL ? nil : text(statement, index)
    }

    private static func date(_ statement: OpaquePointer?, _ index: Int32) -> Date? {
        sqlite3_column_type(statement, index) == SQLITE_NULL
            ? nil
            : Date(timeIntervalSince1970: sqlite3_column_double(statement, index))
    }

    private static func lastComponent(of path: String) -> String {
        (path as NSString).lastPathComponent
    }

    fileprivate static func errorMessage(_ database: OpaquePointer?) -> String {
        guard let database, let pointer = sqlite3_errmsg(database) else { return String(localized: "Unknown error") }
        return String(cString: pointer)
    }
}

final class ScanWriter {
    private var connection: OpaquePointer?
    private var entryStatement: OpaquePointer?
    private var pathLookupStatement: OpaquePointer?
    private var pathInsertStatement: OpaquePointer?
    private var pathIDs: [String: Int64] = [:]
    private var scanKey: Int64 = 0
    private var isFinished = false

    init(url: URL) throws {
        connection = try StorageDatabase.openConnection(at: url)
        try StorageDatabase.configure(connection)
        entryStatement = try StorageDatabase.prepare(connection, """
        INSERT OR REPLACE INTO entries(
            scan_key, path_id, parent_id, kind, logical_size, allocated_size,
            shared_size, modified_at, is_package, is_hidden, read_error
        ) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """)
        pathLookupStatement = try StorageDatabase.prepare(connection, "SELECT id FROM paths WHERE path = ?;")
        pathInsertStatement = try StorageDatabase.prepare(connection, "INSERT INTO paths(path) VALUES (?);")
    }

    deinit {
        sqlite3_finalize(entryStatement)
        sqlite3_finalize(pathLookupStatement)
        sqlite3_finalize(pathInsertStatement)
        sqlite3_close(connection)
    }

    func begin(_ scan: ScanRecord) throws {
        try StorageDatabase.execute(connection, "BEGIN IMMEDIATE TRANSACTION;")
        let statement = try StorageDatabase.prepare(connection, """
        INSERT INTO scans(
            id, started_at, finished_at, root_path, volume_name, total_capacity,
            free_space, status, item_count, error_count, excluded_cloud_count,
            included_cloud_providers, full_disk_access, engine_version, minimum_recorded_size
        ) VALUES (?, ?, NULL, ?, ?, ?, ?, ?, 0, 0, 0, ?, ?, ?, ?);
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
        sqlite3_bind_int64(statement, 10, Int64(scan.engineVersion))
        sqlite3_bind_int64(statement, 11, scan.minimumRecordedSize)
        try step(statement)
        scanKey = sqlite3_last_insert_rowid(connection)
    }

    func insert(_ entry: StorageEntry) throws {
        guard let statement = entryStatement else { return }
        let pathID = try pathID(for: entry.path)
        let parentID = try entry.parentPath.map { try self.pathID(for: $0) }
        sqlite3_reset(statement)
        sqlite3_clear_bindings(statement)
        sqlite3_bind_int64(statement, 1, scanKey)
        sqlite3_bind_int64(statement, 2, pathID)
        if let parentID {
            sqlite3_bind_int64(statement, 3, parentID)
        } else {
            sqlite3_bind_null(statement, 3)
        }
        StorageDatabase.bind(entry.kind.rawValue, to: statement, at: 4)
        sqlite3_bind_int64(statement, 5, entry.logicalSize)
        sqlite3_bind_int64(statement, 6, entry.allocatedSize)
        sqlite3_bind_int64(statement, 7, entry.sharedSize)
        if let modificationDate = entry.modificationDate {
            sqlite3_bind_double(statement, 8, modificationDate.timeIntervalSince1970)
        } else {
            sqlite3_bind_null(statement, 8)
        }
        sqlite3_bind_int(statement, 9, entry.isPackage ? 1 : 0)
        sqlite3_bind_int(statement, 10, entry.isHidden ? 1 : 0)
        StorageDatabase.bind(entry.readError, to: statement, at: 11)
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
        // The whole scan went through the log: give that space back now. A reader
        // still busy can delay it; the next maintenance pass will finish the job.
        try? StorageDatabase.execute(connection, "PRAGMA wal_checkpoint(TRUNCATE);")
    }

    func rollback() {
        guard !isFinished else { return }
        try? StorageDatabase.execute(connection, "ROLLBACK;")
        isFinished = true
    }

    private func pathID(for path: String) throws -> Int64 {
        if let cached = pathIDs[path] { return cached }
        let id: Int64
        sqlite3_reset(pathLookupStatement)
        StorageDatabase.bind(path, to: pathLookupStatement, at: 1)
        switch sqlite3_step(pathLookupStatement) {
        case SQLITE_ROW:
            id = sqlite3_column_int64(pathLookupStatement, 0)
        case SQLITE_DONE:
            sqlite3_reset(pathInsertStatement)
            StorageDatabase.bind(path, to: pathInsertStatement, at: 1)
            try step(pathInsertStatement)
            id = sqlite3_last_insert_rowid(connection)
        default:
            throw DatabaseError.execution(StorageDatabase.errorMessage(connection))
        }
        pathIDs[path] = id
        return id
    }

    private func step(_ statement: OpaquePointer?) throws {
        guard sqlite3_step(statement) == SQLITE_DONE else {
            throw DatabaseError.execution(StorageDatabase.errorMessage(connection))
        }
    }
}


extension StorageDatabase {
    /// Serializes a consistent snapshot, including every recorded entry, not just visible rows.
    func exportJSON(to destination: URL, scanIDs: [UUID], selectedScanID: UUID?, referenceScanID: UUID?) throws {
        try queue.sync {
            try Self.execute(connection, "BEGIN TRANSACTION;")
            defer { try? Self.execute(connection, "ROLLBACK;") }
            let records = try readScans()
            let selected = scanIDs.compactMap { id in records.first { $0.id == id && $0.status == .completed } }
            guard !selected.isEmpty, selected.count == scanIDs.count, Set(scanIDs).count == scanIDs.count else {
                throw DatabaseError.execution(String(localized: "A snapshot to export is no longer available."))
            }
            try ScanExport.write(to: destination, scans: selected, selectedScanID: selectedScanID, referenceScanID: referenceScanID) { scan, emit in
                let statement = try Self.prepare(connection, """
                SELECT p.path, parent.path, e.kind, e.logical_size, e.allocated_size,
                       e.shared_size, e.modified_at, e.is_package, e.is_hidden, e.read_error
                FROM entries e
                JOIN scans s ON s.key = e.scan_key
                JOIN paths p ON p.id = e.path_id
                LEFT JOIN paths parent ON parent.id = e.parent_id
                WHERE s.id = ? ORDER BY p.path;
                """)
                defer { sqlite3_finalize(statement) }
                Self.bind(scan.id.uuidString, to: statement, at: 1)
                while true {
                    let status = sqlite3_step(statement)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw DatabaseError.execution(Self.errorMessage(connection)) }
                    let path = Self.text(statement, 0)
                    let parent = Self.optionalText(statement, 1)
                    try emit(StorageEntry(
                        scanID: scan.id, path: path, parentPath: parent,
                        name: parent == nil ? scan.volumeName : Self.lastComponent(of: path),
                        kind: StorageEntry.Kind(rawValue: Self.text(statement, 2)) ?? .other,
                        logicalSize: sqlite3_column_int64(statement, 3),
                        allocatedSize: sqlite3_column_int64(statement, 4),
                        modificationDate: Self.date(statement, 6),
                        isPackage: sqlite3_column_int(statement, 7) != 0,
                        isHidden: sqlite3_column_int(statement, 8) != 0,
                        readError: Self.optionalText(statement, 9),
                        sharedSize: sqlite3_column_int64(statement, 5)
                    ))
                }
            }
        }
    }
}
