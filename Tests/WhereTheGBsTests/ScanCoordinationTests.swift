import Foundation
import XCTest
@testable import WhereTheGBs

final class ScanCoordinationTests: XCTestCase {
    private var directory: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsCoordination-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testSecondLockIsRefusedWhileFirstIsHeld() throws {
        let first = try XCTUnwrap(ScanLock.tryAcquire(in: directory))
        XCTAssertNil(try ScanLock.tryAcquire(in: directory))
        XCTAssertTrue(ScanLock.isHeld(in: directory))

        first.release()
        XCTAssertFalse(ScanLock.isHeld(in: directory))
        let again = try ScanLock.tryAcquire(in: directory)
        XCTAssertNotNil(again)
        again?.release()
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.appendingPathComponent("scan.lock").path))
    }

    func testStatusRoundTripsAtomicallyWithPrivatePermissions() throws {
        let store = ScanStatusStore(directory: directory)
        XCTAssertNil(store.read())
        let started = Date(timeIntervalSince1970: 1_800_000_000)
        let status = ScanStatus(
            jobID: UUID(), origin: .agent, state: .completed,
            startedAt: started, updatedAt: started.addingTimeInterval(60), finishedAt: started.addingTimeInterval(60),
            itemCount: 42, bytesSeen: 9_000_000, errorCount: 1, scanID: UUID(), failure: nil
        )
        try store.write(status)
        XCTAssertEqual(store.read(), status)

        let file = directory.appendingPathComponent("scan-status.json")
        let permissions = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(permissions?.intValue, 0o600)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(leftovers, ["scan-status.json"])
    }

    func testCancelRequestMatchesOnlyItsJob() throws {
        let request = ScanCancelRequest(directory: directory)
        let job = UUID()
        XCTAssertFalse(request.isRequested(for: job))
        try request.request(jobID: job)
        XCTAssertTrue(request.isRequested(for: job))
        XCTAssertFalse(request.isRequested(for: UUID()))
        request.clear()
        XCTAssertFalse(request.isRequested(for: job))
    }

    // MARK: Coordinated scan

    private func makeTree() throws -> URL {
        let root = directory.appendingPathComponent("Root", isDirectory: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Nested"), withIntermediateDirectories: true)
        try Data(repeating: 7, count: 4_096).write(to: root.appendingPathComponent("Nested/sample.bin"))
        return root
    }

    private func makeJob(_ jobID: UUID = UUID(), root: URL) throws -> (ScanJob, StorageDatabase) {
        let database = try StorageDatabase(url: directory.appendingPathComponent("history.sqlite"))
        let job = ScanJob(database: database, jobID: jobID, origin: .agent, rootURL: root, minimumRecordedFileSize: 0)
        return (job, database)
    }

    func testJobWritesCompletedStatusBeforeReleasingTheLock() async throws {
        let jobID = UUID()
        let (job, database) = try makeJob(jobID, root: try makeTree())
        let scanID = try await job.run(options: .withoutClouds)

        let status = try XCTUnwrap(ScanStatusStore(directory: directory).read())
        XCTAssertEqual(status.jobID, jobID)
        XCTAssertEqual(status.state, .completed)
        XCTAssertEqual(status.scanID, scanID)
        XCTAssertEqual(status.origin, .agent)
        XCTAssertGreaterThan(status.itemCount, 0)
        XCTAssertNotNil(status.finishedAt)
        XCTAssertFalse(ScanLock.isHeld(in: directory))
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.appendingPathComponent("scan.cancel").path))
        XCTAssertEqual(try database.scans().map(\.id), [scanID])
    }

    func testSecondJobIsRefusedWhileOneRuns() async throws {
        let (job, _) = try makeJob(root: try makeTree())
        let earlier = ScanStatus(
            jobID: UUID(), origin: .app, state: .running,
            startedAt: Date(timeIntervalSince1970: 1_800_000_000), updatedAt: Date(timeIntervalSince1970: 1_800_000_000), finishedAt: nil,
            itemCount: 3, bytesSeen: 3, errorCount: 0, scanID: nil, failure: nil
        )
        try ScanStatusStore(directory: directory).write(earlier)
        let lock = try XCTUnwrap(ScanLock.tryAcquire(in: directory))
        defer { lock.release() }
        do {
            _ = try await job.run(options: .withoutClouds)
            XCTFail("A second scan must be refused")
        } catch DatabaseError.scanInProgress {}
        XCTAssertEqual(ScanStatusStore(directory: directory).read(), earlier)
    }

    func testCancelRequestStopsTheJob() async throws {
        let jobID = UUID()
        let (job, database) = try makeJob(jobID, root: try makeTree())
        try ScanCancelRequest(directory: directory).request(jobID: jobID)
        do {
            _ = try await job.run(options: .withoutClouds)
            XCTFail("A cancelled scan must not complete")
        } catch is CancellationError {}
        XCTAssertEqual(ScanStatusStore(directory: directory).read()?.state, .cancelled)
        XCTAssertTrue(try database.scans().isEmpty)
        XCTAssertFalse(ScanCancelRequest(directory: directory).isRequested(for: jobID))
    }

    func testInterruptedScanIsDetected() async throws {
        let crashed = ScanStatus(
            jobID: UUID(), origin: .agent, state: .running, startedAt: Date(), updatedAt: Date(), finishedAt: nil,
            itemCount: 3, bytesSeen: 3, errorCount: 0, scanID: nil, failure: nil
        )
        try ScanStatusStore(directory: directory).write(crashed)
        let observation = ScanObservation.current(in: directory)
        XCTAssertTrue(observation.isInterrupted)
        XCTAssertFalse(observation.isRunning)

        let (job, _) = try makeJob(root: try makeTree())
        _ = try await job.run(options: .withoutClouds)
        XCTAssertFalse(ScanObservation.current(in: directory).isInterrupted)
    }

    func testLockHeldWithoutRunningStatusIsBusyNotRunning() throws {
        try ScanStatusStore(directory: directory).write(ScanStatus(
            jobID: UUID(), origin: .agent, state: .completed, startedAt: Date(), updatedAt: Date(), finishedAt: Date(),
            itemCount: 3, bytesSeen: 3, errorCount: 0, scanID: UUID(), failure: nil
        ))
        let maintenance = try XCTUnwrap(ScanLock.tryAcquire(in: directory))
        defer { maintenance.release() }
        let observation = ScanObservation.current(in: directory)
        XCTAssertFalse(observation.isRunning, "Maintenance or a deletion holds the lock, not a scan")
        XCTAssertTrue(observation.isBusy)
        XCTAssertFalse(observation.isInterrupted)
    }

    func testJobWaitsBrieflyForTheLock() async throws {
        let root = try makeTree()
        let database = try StorageDatabase(url: directory.appendingPathComponent("history.sqlite"))
        let maintenance = try XCTUnwrap(ScanLock.tryAcquire(in: directory))
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { maintenance.release() }
        let job = ScanJob(database: database, jobID: UUID(), origin: .agent, rootURL: root, minimumRecordedFileSize: 0, lockWait: 3)
        let scanID = try await job.run(options: .withoutClouds)
        XCTAssertEqual(ScanStatusStore(directory: directory).read()?.scanID, scanID)
    }
}
