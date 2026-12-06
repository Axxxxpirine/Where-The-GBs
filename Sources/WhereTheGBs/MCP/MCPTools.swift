import Foundation

/// The six tools of the MCP server. Every call opens the history read-only and closes
/// it at once: the server never holds the database while a scan writes to it.
final class MCPTools: MCPToolProvider {
    private let databaseURL: URL
    private let launcher: ScanLaunching
    private let startTimeout: TimeInterval
    private let volumeURL: URL
    private let home: String
    /// Jobs this server launched that have not written a status yet (slow first launch).
    private var pendingJobs: [UUID: Date] = [:]

    private var directory: URL { databaseURL.deletingLastPathComponent() }

    init(
        databaseURL: URL,
        launcher: ScanLaunching,
        startTimeout: TimeInterval = 5,
        volumeURL: URL = DiskScanner.defaultRootURL,
        home: String = NSHomeDirectory()
    ) {
        self.databaseURL = databaseURL
        self.launcher = launcher
        self.startTimeout = startTimeout
        self.volumeURL = volumeURL
        self.home = home
    }

    private struct ToolError: Error {
        let message: String
    }

    /// The export notes an agent needs to read sizes and changes correctly.
    static let readingNotes = [
        ScanExport.notes[0],
        "Sizes are integers in bytes (1 GB = 1,000,000,000 bytes); display is a readable form.",
        ScanExport.notes[2],
        ScanExport.notes[5],
        ScanExport.notes[8]
    ]

    // MARK: Definitions

    var definitions: [[String: Any]] {
        let id: [String: Any] = ["type": "string", "description": "Snapshot id (UUID) from list_snapshots."]
        return [
            [
                "name": "list_snapshots",
                "description": "Lists the completed disk snapshots, newest first, with used and free space, plus the current free space of the volume.",
                "inputSchema": ["type": "object", "properties": [String: Any]()],
                "annotations": ["readOnlyHint": true]
            ],
            [
                "name": "start_scan",
                "description": "Starts a full scan of the internal disk in the background, with the app's Full Disk Access and its cloud settings. Returns at once; a scan takes a few minutes. Poll scan_status until it completes.",
                "inputSchema": ["type": "object", "properties": [String: Any]()]
            ],
            [
                "name": "scan_status",
                "description": "Reports the current or last scan: running (with progress), completed (with the new snapshot id), cancelled, failed (with the reason) or interrupted.",
                "inputSchema": ["type": "object", "properties": ["job_id": ["type": "string", "description": "Job id returned by start_scan."]]],
                "annotations": ["readOnlyHint": true]
            ],
            [
                "name": "cancel_scan",
                "description": "Cancels the scan in progress, whether an agent or the app started it. Nothing is recorded for a cancelled scan.",
                "inputSchema": ["type": "object", "properties": [String: Any]()]
            ],
            [
                "name": "compare_snapshots",
                "description": "Compares two snapshots and returns the largest changes. By default, the latest snapshot against the most recent earlier compatible one. Folder changes include their children, so rows do not add up.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "current": id,
                        "reference": id,
                        "limit": ["type": "integer", "minimum": 1, "maximum": 500, "default": 50],
                        "direction": ["type": "string", "enum": ["all", "increases", "decreases"], "default": "all"]
                    ]
                ],
                "annotations": ["readOnlyHint": true]
            ],
            [
                "name": "list_folder",
                "description": "Lists a folder of a snapshot by size, with changes when compare_with is given. Accepts ~/…, /Users/… or the full path on the scanned volume; empty lists the top level.",
                "inputSchema": [
                    "type": "object",
                    "properties": [
                        "path": ["type": "string"],
                        "snapshot": id,
                        "compare_with": id,
                        "limit": ["type": "integer", "minimum": 1, "maximum": 500, "default": 100]
                    ]
                ],
                "annotations": ["readOnlyHint": true]
            ]
        ]
    }

    // MARK: Calls

    func call(name: String, arguments: [String: Any]) async -> MCPToolResult {
        do {
            let result: [String: Any]
            switch name {
            case "list_snapshots": result = try listSnapshots()
            case "start_scan": result = try await startScan()
            case "scan_status": result = try scanStatus(arguments)
            case "cancel_scan": result = try cancelScan()
            case "compare_snapshots": result = try compareSnapshots(arguments)
            case "list_folder": result = try listFolder(arguments)
            default: throw ToolError(message: "Unknown tool: \(name)")
            }
            return MCPToolResult(text: Self.json(result), isError: false)
        } catch let error as ToolError {
            return MCPToolResult(text: error.message, isError: true)
        } catch {
            return MCPToolResult(text: error.localizedDescription, isError: true)
        }
    }

    private func listSnapshots() throws -> [String: Any] {
        let scans: [ScanRecord]
        do {
            scans = try openDatabase().scans().filter { $0.status == .completed }
        } catch DatabaseError.missing {
            scans = []
        }
        let values = try? volumeURL.resourceValues(forKeys: [.volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey])
        let total = Int64(values?.volumeTotalCapacity ?? 0)
        let free = values?.volumeAvailableCapacityForImportantUsage ?? 0
        return [
            "snapshots": scans.map(Self.summary),
            "currentVolume": ["totalBytes": total, "freeBytes": free, "usedBytes": max(0, total - free), "display": ByteCount.string(free) + " free"]
        ]
    }

    private func startScan() async throws -> [String: Any] {
        // Maintenance or a deletion holds the history for a moment: wait for it.
        var observation = ScanObservation.current(in: directory)
        let busyDeadline = Date().addingTimeInterval(startTimeout)
        while observation.isBusy && Date() < busyDeadline {
            try await Task.sleep(nanoseconds: 200_000_000)
            observation = ScanObservation.current(in: directory)
        }
        if observation.isRunning {
            return ["started": false, "reason": "alreadyRunning", "status": statusObject(jobID: nil)]
        }
        if observation.isBusy {
            return ["started": false, "reason": "historyBusy", "detail": "The history is being updated or compacted. Try again in a moment."]
        }
        let jobID = UUID()
        try launcher.launch(jobID: jobID)
        pendingJobs[jobID] = Date()
        let store = ScanStatusStore(directory: directory)
        let deadline = Date().addingTimeInterval(startTimeout)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 200_000_000)
            guard let status = store.read(), status.jobID == jobID else { continue }
            pendingJobs[jobID] = nil
            if status.state == .failed {
                throw ToolError(message: Self.explain(failure: status.failure))
            }
            return ["started": true, "jobID": jobID.uuidString, "status": statusObject(jobID: jobID)]
        }
        // A first launch after an install can take longer (Gatekeeper, history update).
        return [
            "started": false,
            "pending": true,
            "jobID": jobID.uuidString,
            "detail": "macOS is still launching the background scan. Call scan_status with this job_id in a few seconds.",
            "suggestedPollIntervalSeconds": 5
        ]
    }

    private func scanStatus(_ arguments: [String: Any]) throws -> [String: Any] {
        let jobID = try optionalUUID(arguments["job_id"], name: "job_id")
        return statusObject(jobID: jobID)
    }

    private func statusObject(jobID: UUID?) -> [String: Any] {
        let observation = ScanObservation.current(in: directory)
        if let jobID, observation.status?.jobID != jobID {
            if let launched = pendingJobs[jobID], Date().timeIntervalSince(launched) < 60 {
                return ["state": "starting", "jobID": jobID.uuidString, "suggestedPollIntervalSeconds": 5]
            }
            return ["state": "unknown", "jobID": jobID.uuidString, "detail": "This job did not start or was replaced by a later scan."]
        }
        if observation.isBusy {
            // Never report an old snapshot while the history is held by upkeep work.
            return ["state": "busy", "detail": "The history is being updated or compacted; no scan is running.", "suggestedPollIntervalSeconds": 5]
        }
        guard let status = observation.status else {
            return ["state": "none", "suggestedPollIntervalSeconds": 5]
        }
        if let jobID { pendingJobs[jobID] = nil }
        let state = observation.isInterrupted ? "interrupted" : status.state.rawValue
        let elapsed = Int((status.finishedAt ?? Date()).timeIntervalSince(status.startedAt))
        return Self.compact([
            "state": state,
            "jobID": status.jobID.uuidString,
            "origin": status.origin.rawValue,
            "startedAt": Self.iso(status.startedAt),
            "finishedAt": status.finishedAt.map(Self.iso),
            "elapsedSeconds": max(0, elapsed),
            "itemCount": status.itemCount,
            "bytesSeen": status.bytesSeen,
            "errorCount": status.errorCount,
            "scanID": status.scanID?.uuidString,
            "failure": status.failure.map(Self.explain(failure:)),
            "suggestedPollIntervalSeconds": 5
        ])
    }

    private func cancelScan() throws -> [String: Any] {
        let observation = ScanObservation.current(in: directory)
        guard observation.isRunning, let status = observation.status, status.state == .running else {
            return ["cancelRequested": false, "reason": "noScanRunning"]
        }
        try ScanCancelRequest(directory: directory).request(jobID: status.jobID)
        return ["cancelRequested": true, "jobID": status.jobID.uuidString]
    }

    private func compareSnapshots(_ arguments: [String: Any]) throws -> [String: Any] {
        let database = try openDatabase()
        let scans = try database.scans().filter { $0.status == .completed }
        let current = try snapshot(arguments["current"], name: "current", in: scans) ?? scans.first
        guard let current else { throw DatabaseError.missing }
        let reference = try snapshot(arguments["reference"], name: "reference", in: scans) ?? defaultReference(for: current, in: scans)
        guard let reference else {
            throw ToolError(message: "No earlier snapshot is comparable with \(current.id.uuidString) (same volume, measurement rules, cloud selection and Full Disk Access). Run start_scan to take a new one.")
        }
        if let reason = Self.incompatibility(current: current, reference: reference) {
            throw ToolError(message: "These snapshots cannot be compared: \(reason)")
        }
        let limit = Self.clamp(arguments["limit"], default: 50)
        let direction = ChangeDirection(rawValue: arguments["direction"] as? String ?? "all") ?? .all
        let changes = try database.largestChanges(currentScanID: current.id, previousScanID: reference.id, limit: limit, direction: direction)
        let usedBefore = reference.totalCapacity - reference.freeSpace
        let usedAfter = current.totalCapacity - current.freeSpace
        return [
            "current": Self.summary(current),
            "reference": Self.summary(reference),
            "usedBytesBefore": usedBefore,
            "usedBytesAfter": usedAfter,
            "usedDelta": usedAfter - usedBefore,
            "usedDeltaDisplay": ByteCount.signedString(usedAfter - usedBefore),
            "changes": changes.map { change in
                [
                    "path": change.path,
                    "kind": change.kind.rawValue,
                    "state": change.state.rawValue,
                    "previousBytes": change.previousSize,
                    "currentBytes": change.currentSize,
                    "deltaBytes": change.delta,
                    "display": ByteCount.signedString(change.delta)
                ] as [String: Any]
            },
            "notes": Self.readingNotes
        ]
    }

    private func listFolder(_ arguments: [String: Any]) throws -> [String: Any] {
        let database = try openDatabase()
        let scans = try database.scans().filter { $0.status == .completed }
        guard let scan = try snapshot(arguments["snapshot"], name: "snapshot", in: scans) ?? scans.first else {
            throw DatabaseError.missing
        }
        let reference = try snapshot(arguments["compare_with"], name: "compare_with", in: scans)
        if let reference, let reason = Self.incompatibility(current: scan, reference: reference) {
            throw ToolError(message: "These snapshots cannot be compared: \(reason)")
        }
        let path = FolderListing.normalize(arguments["path"] as? String ?? "", rootPath: scan.rootPath, home: home)
        guard let folder = try database.entry(scanID: scan.id, path: path, comparedWith: reference?.id) else {
            throw ToolError(message: "\(path) is not recorded in this snapshot: below the 8 MB detail threshold, not measured, or nonexistent.")
        }
        var rows: [StorageEntry] = []
        if folder.canExpand {
            let current = try database.children(scanID: scan.id, parentPath: path, comparedWith: reference?.id)
            let removed = try reference.map { try database.removedChildren(scanID: scan.id, parentPath: path, previousScanID: $0.id) } ?? []
            rows = FolderListing.rows(of: folder, current: current, removed: removed)
        }
        let limit = Self.clamp(arguments["limit"], default: 100)
        return [
            "snapshot": Self.summary(scan),
            "compareWith": reference.map(Self.summary) ?? NSNull(),
            "folder": entryObject(folder, comparing: reference != nil),
            "isPrivate": PrivacyRules.isPrivateRoot(path) || PrivacyRules.isInsidePrivateRoot(path),
            "rows": rows.prefix(limit).map { entryObject($0, comparing: reference != nil) },
            "totalCount": rows.count,
            "truncated": rows.count > limit,
            "notes": Self.readingNotes
        ]
    }

    // MARK: Helpers

    private func openDatabase() throws -> StorageDatabase {
        try StorageDatabase(url: databaseURL, mode: .readOnly)
    }

    private func entryObject(_ entry: StorageEntry, comparing: Bool) -> [String: Any] {
        let state: String? = if entry.isRemoved {
            "removed"
        } else if comparing {
            entry.previousAllocatedSize == nil ? "added" : "changed"
        } else {
            nil
        }
        return Self.compact([
            "path": entry.kind == .aggregate ? nil : entry.path,
            "name": entry.name,
            "kind": entry.kind.rawValue,
            "bytes": entry.allocatedSize,
            "display": ByteCount.string(entry.allocatedSize),
            "previousBytes": entry.previousAllocatedSize,
            "deltaBytes": entry.isRemoved ? entry.previousAllocatedSize.map { -$0 } : entry.delta,
            "state": state,
            "readError": entry.readError
        ])
    }

    private func defaultReference(for current: ScanRecord, in scans: [ScanRecord]) -> ScanRecord? {
        scans.first { $0.startedAt < current.startedAt && current.isComparable(with: $0) }
    }

    private func snapshot(_ value: Any?, name: String, in scans: [ScanRecord]) throws -> ScanRecord? {
        guard let id = try optionalUUID(value, name: name) else { return nil }
        guard let scan = scans.first(where: { $0.id == id }) else {
            throw ToolError(message: "No completed snapshot has the id \(id.uuidString). Use list_snapshots.")
        }
        return scan
    }

    private func optionalUUID(_ value: Any?, name: String) throws -> UUID? {
        guard let text = value as? String, !text.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        guard let id = UUID(uuidString: text.trimmingCharacters(in: .whitespaces)) else {
            throw ToolError(message: "\(name) must be a snapshot id (UUID).")
        }
        return id
    }

    static func incompatibility(current: ScanRecord, reference: ScanRecord) -> String? {
        if current.id == reference.id { return "it is the same snapshot." }
        if reference.startedAt >= current.startedAt { return "the reference must be earlier than the current snapshot." }
        if current.rootPath != reference.rootPath { return "they measured different volumes." }
        if current.engineVersion != reference.engineVersion {
            return "they used different measurement rules (engine \(reference.engineVersion) and \(current.engineVersion))."
        }
        if current.includedCloudProviders != reference.includedCloudProviders {
            let describe = { (names: [String]) in names.isEmpty ? "none" : names.joined(separator: ", ") }
            return "they included different cloud storage (\(describe(reference.includedCloudProviders)) and \(describe(current.includedCloudProviders)))."
        }
        if current.hadFullDiskAccess != reference.hadFullDiskAccess { return "one of them was taken without Full Disk Access." }
        return nil
    }

    static func explain(failure: String?) -> String {
        switch failure {
        case BackgroundScan.missingAccessFailure:
            "Where The GBs? does not have Full Disk Access. Grant it in System Settings > Privacy & Security > Full Disk Access, then start the scan again."
        case let failure?: failure
        case nil: "The scan failed."
        }
    }

    private static func summary(_ scan: ScanRecord) -> [String: Any] {
        let used = scan.totalCapacity - scan.freeSpace
        return compact([
            "id": scan.id.uuidString,
            "startedAt": iso(scan.startedAt),
            "finishedAt": scan.finishedAt.map(iso),
            "volumeName": scan.volumeName,
            "usedBytes": used,
            "freeBytes": scan.freeSpace,
            "display": ByteCount.string(used) + " used, " + ByteCount.string(scan.freeSpace) + " free",
            "itemCount": scan.itemCount,
            "errorCount": scan.errorCount,
            "includedCloudProviders": scan.includedCloudProviders,
            "hadFullDiskAccess": scan.hadFullDiskAccess,
            "engineVersion": scan.engineVersion,
            "usesCurrentEngine": scan.usesCurrentEngine
        ])
    }

    private static func clamp(_ value: Any?, default fallback: Int) -> Int {
        let requested = (value as? NSNumber)?.intValue ?? fallback
        return min(500, max(1, requested))
    }

    private static func iso(_ date: Date) -> String {
        ISO8601DateFormatter().string(from: date)
    }

    private static func compact(_ values: [String: Any?]) -> [String: Any] {
        values.compactMapValues { $0 }
    }

    private static func json(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
