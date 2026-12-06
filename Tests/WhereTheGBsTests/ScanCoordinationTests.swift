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
}
