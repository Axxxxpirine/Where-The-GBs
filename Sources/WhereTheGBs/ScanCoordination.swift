import Darwin
import Foundation

/// Coordinates scans between the interface, the background scan and the MCP server,
/// which can run in separate processes. All files live next to the history.

/// One scan at a time across processes. The lock file is never deleted: removing it
/// while another process holds it would let a third process take a second lock.
final class ScanLock {
    private var descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        release()
    }

    static func lockURL(in directory: URL) -> URL {
        directory.appendingPathComponent("scan.lock")
    }

    /// Returns nil when another holder (any process, or another descriptor in this one) has the lock.
    static func tryAcquire(in directory: URL) throws -> ScanLock? {
        let descriptor = open(lockURL(in: directory).path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(descriptor)
            if error == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        return ScanLock(descriptor: descriptor)
    }

    /// Retries for a short while: maintenance, a deletion or another process's probe
    /// may hold the lock for a moment.
    static func acquire(in directory: URL, waitingUpTo timeout: TimeInterval) async throws -> ScanLock? {
        let deadline = Date().addingTimeInterval(timeout)
        while true {
            if let lock = try tryAcquire(in: directory) { return lock }
            guard Date() < deadline else { return nil }
            try await Task.sleep(nanoseconds: 50_000_000)
        }
    }

    static func isHeld(in directory: URL) -> Bool {
        guard let lock = try? tryAcquire(in: directory) else { return true }
        lock.release()
        return false
    }

    func release() {
        guard descriptor >= 0 else { return }
        close(descriptor)
        descriptor = -1
    }
}

/// What a scan reports to other processes. It never holds a path: the current one
/// may lie inside a protected personal folder.
struct ScanStatus: Codable, Equatable, Sendable {
    enum Origin: String, Codable, Sendable {
        case app
        case agent
    }

    enum State: String, Codable, Sendable {
        case running
        case completed
        case cancelled
        case failed
    }

    var jobID: UUID
    var origin: Origin
    var state: State
    var startedAt: Date
    var updatedAt: Date
    var finishedAt: Date?
    var itemCount: Int
    var bytesSeen: Int64
    var errorCount: Int
    var scanID: UUID?
    var failure: String?
}

struct ScanStatusStore {
    let url: URL

    init(directory: URL) {
        url = directory.appendingPathComponent("scan-status.json")
    }

    func read() -> ScanStatus? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(ScanStatus.self, from: data)
    }

    /// Writes a private sibling file, then renames it: a reader never sees half a status.
    func write(_ status: ScanStatus) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(status)
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".scan-status-\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temporary.path, contents: data, attributes: [.posixPermissions: 0o600]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        guard rename(temporary.path, url.path) == 0 else {
            let error = errno
            try? FileManager.default.removeItem(at: temporary)
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
    }
}

/// Cooperative cancellation: a file naming the job to stop. No signal is sent, so
/// cancelling a scan run by the interface never quits the interface.
struct ScanCancelRequest {
    let url: URL

    init(directory: URL) {
        url = directory.appendingPathComponent("scan.cancel")
    }

    func request(jobID: UUID) throws {
        let data = Data(jobID.uuidString.utf8)
        if FileManager.default.fileExists(atPath: url.path) {
            try data.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } else if !FileManager.default.createFile(atPath: url.path, contents: data, attributes: [.posixPermissions: 0o600]) {
            throw CocoaError(.fileWriteUnknown)
        }
    }

    func isRequested(for jobID: UUID) -> Bool {
        guard let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return false }
        return UUID(uuidString: text.trimmingCharacters(in: .whitespacesAndNewlines)) == jobID
    }

    func clear() {
        try? FileManager.default.removeItem(at: url)
    }
}

/// What another process sees of the current scan. The lock is checked before the
/// status: a scan writes its final status before releasing the lock, so a free lock
/// next to a "running" status can only mean the scan was interrupted.
/// Maintenance, deletions and schema updates hold the same lock without a running
/// status: that is "busy", never a scan.
struct ScanObservation: Sendable {
    let lockHeld: Bool
    let status: ScanStatus?

    var isRunning: Bool { lockHeld && status?.state == .running }
    var isBusy: Bool { lockHeld && !isRunning }
    var isInterrupted: Bool { !lockHeld && status?.state == .running }

    static func current(in directory: URL) -> ScanObservation {
        let lockHeld = ScanLock.isHeld(in: directory)
        return ScanObservation(lockHeld: lockHeld, status: ScanStatusStore(directory: directory).read())
    }
}
