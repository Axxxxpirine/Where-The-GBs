import Foundation

/// One scan coordinated with other processes: it holds the scan lock, reports its
/// status about once a second and stops when a cancel request names it.
final class ScanJob: @unchecked Sendable {
    private let database: StorageDatabase
    private let jobID: UUID
    private let origin: ScanStatus.Origin
    private let rootURL: URL
    private let minimumRecordedFileSize: Int64
    private let tickInterval: TimeInterval
    private let lockWait: TimeInterval
    private let directory: URL

    init(
        database: StorageDatabase,
        jobID: UUID,
        origin: ScanStatus.Origin,
        rootURL: URL = DiskScanner.defaultRootURL,
        minimumRecordedFileSize: Int64 = DiskScanner.defaultMinimumRecordedFileSize,
        tickInterval: TimeInterval = 1,
        lockWait: TimeInterval = 1
    ) {
        self.database = database
        self.jobID = jobID
        self.origin = origin
        self.rootURL = rootURL
        self.minimumRecordedFileSize = minimumRecordedFileSize
        self.tickInterval = tickInterval
        self.lockWait = lockWait
        directory = database.url.deletingLastPathComponent()
    }

    private final class Latest: @unchecked Sendable {
        private let lock = NSLock()
        private var value: ScanProgress?

        func set(_ progress: ScanProgress) {
            lock.lock()
            value = progress
            lock.unlock()
        }

        func get() -> ScanProgress? {
            lock.lock()
            defer { lock.unlock() }
            return value
        }
    }

    func run(
        options: DiskScanner.Options,
        progress: @escaping @Sendable (ScanProgress) -> Void = { _ in }
    ) async throws -> UUID {
        guard let lock = try await ScanLock.acquire(in: directory, waitingUpTo: lockWait) else {
            throw DatabaseError.scanInProgress
        }
        let store = ScanStatusStore(directory: directory)
        let cancelRequest = ScanCancelRequest(directory: directory)
        let started = Date()
        let initial = ScanStatus(
            jobID: jobID, origin: origin, state: .running, startedAt: started, updatedAt: started,
            finishedAt: nil, itemCount: 0, bytesSeen: 0, errorCount: 0, scanID: nil, failure: nil
        )
        try? store.write(initial)

        let latest = Latest()
        let result: Result<UUID, Error>
        if cancelRequest.isRequested(for: jobID) {
            result = .failure(CancellationError())
        } else {
            let scanner = DiskScanner(database: database, minimumRecordedFileSize: minimumRecordedFileSize)
            let rootURL = rootURL
            let scanTask = Task {
                try await scanner.scan(rootURL: rootURL, options: options) { value in
                    latest.set(value)
                    progress(value)
                }
            }
            let jobID = jobID
            let tick = UInt64(tickInterval * 1_000_000_000)
            let monitor = Task {
                while !Task.isCancelled {
                    if cancelRequest.isRequested(for: jobID) {
                        scanTask.cancel()
                        return
                    }
                    if let value = latest.get() {
                        var status = initial
                        status.updatedAt = Date()
                        status.itemCount = value.itemCount
                        status.bytesSeen = value.bytesSeen
                        status.errorCount = value.errorCount
                        try? store.write(status)
                    }
                    try? await Task.sleep(nanoseconds: tick)
                }
            }
            result = await withTaskCancellationHandler {
                await scanTask.result
            } onCancel: {
                scanTask.cancel()
            }
            monitor.cancel()
            await monitor.value
        }

        var final = initial
        let finished = Date()
        final.updatedAt = finished
        final.finishedAt = finished
        if let value = latest.get() {
            final.itemCount = value.itemCount
            final.bytesSeen = value.bytesSeen
            final.errorCount = value.errorCount
        }
        switch result {
        case .success(let scanID):
            final.state = .completed
            final.scanID = scanID
            if let record = try? database.scans().first(where: { $0.id == scanID }) {
                final.itemCount = record.itemCount
                final.errorCount = record.errorCount
            }
        case .failure(let error) where error is CancellationError:
            final.state = .cancelled
        case .failure(let error):
            final.state = .failed
            final.failure = error.localizedDescription
        }
        // The final status goes out before the lock: a free lock next to a running
        // status would otherwise read as an interrupted scan.
        try? store.write(final)
        cancelRequest.clear()
        lock.release()
        try? database.performMaintenance()
        return try result.get()
    }
}
