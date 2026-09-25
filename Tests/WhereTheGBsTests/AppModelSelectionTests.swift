import Foundation
import XCTest
@testable import WhereTheGBs

@MainActor
final class AppModelSelectionTests: XCTestCase {
    func testChangingScanReplacesIncompatibleComparisonAndClearsInspector() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let old = try fixture.addScan(daysAgo: 3, clouds: [])
        let current = try fixture.addScan(daysAgo: 2, clouds: [])
        let cloudScan = try fixture.addScan(daysAgo: 1, clouds: ["Drive"])
        await fixture.model.refreshScans(selecting: current)
        XCTAssertEqual(fixture.model.comparisonScanID, old)
        fixture.model.selectedEntry = fixture.model.rootEntries.first

        fixture.model.selectedScanID = cloudScan
        await fixture.model.reloadSelection()

        XCTAssertNil(fixture.model.comparisonScanID)
        XCTAssertNil(fixture.model.selectedEntry)
        XCTAssertEqual(fixture.model.rootEntries.map(\.scanID), [cloudScan])
        XCTAssertTrue(fixture.model.changes.isEmpty)
        XCTAssertFalse(fixture.model.isLoadingSelection)
    }

    func testDeletionUsesConfirmedIDAfterSelectionChanges() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let confirmed = try fixture.addScan(daysAgo: 2, clouds: [])
        let other = try fixture.addScan(daysAgo: 1, clouds: [])
        await fixture.model.refreshScans(selecting: confirmed)
        fixture.model.selectedScanID = other

        await fixture.model.deleteScan(id: confirmed)

        XCTAssertEqual(fixture.model.scans.map(\.id), [other])
        XCTAssertEqual(fixture.model.selectedScanID, other)
        XCTAssertNil(fixture.model.comparisonScanID)
    }

    func testReferenceIsAnEarlierScanMeasuredTheSameWay() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let previousEngine = try fixture.addScan(daysAgo: 4, clouds: [], engineVersion: 2)
        let first = try fixture.addScan(daysAgo: 3, clouds: [])
        let second = try fixture.addScan(daysAgo: 2, clouds: [])

        await fixture.model.refreshScans(selecting: first)
        XCTAssertNil(fixture.model.comparisonScanID, "Another engine or a later scan is never a reference")
        XCTAssertTrue(fixture.model.compatibleComparisonScans.isEmpty)

        fixture.model.selectedScanID = second
        await fixture.model.reloadSelection()
        XCTAssertEqual(fixture.model.comparisonScanID, first)
        XCTAssertEqual(fixture.model.compatibleComparisonScans.map(\.id), [first])
        XCTAssertFalse(fixture.model.compatibleComparisonScans.contains { $0.id == previousEngine })
    }

    func testSelectionChangesLoadOnce() async throws {
        let fixture = try Fixture()
        defer { fixture.cleanup() }
        let first = try fixture.addScan(daysAgo: 2, clouds: [])
        let second = try fixture.addScan(daysAgo: 1, clouds: [])
        await fixture.model.refreshScans(selecting: first)

        fixture.model.selectedScanID = second
        fixture.model.comparisonScanID = first
        await fixture.model.reloadSelection()

        XCTAssertEqual(fixture.model.rootEntries.map(\.scanID), [second])
        XCTAssertEqual(fixture.model.rootEntries.first?.previousAllocatedSize, 500_000)
        XCTAssertFalse(fixture.model.isLoadingSelection)
    }

    func testFullDiskAccessProbe() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("WhereTheGBs-home-\(UUID())")
        defer { try? FileManager.default.removeItem(at: home) }
        XCTAssertTrue(AppModel.probeFullDiskAccess(home: home.path), "Without any protected folder, scanning is not blocked")

        let mail = home.appendingPathComponent("Library/Mail")
        try FileManager.default.createDirectory(at: mail, withIntermediateDirectories: true)
        XCTAssertTrue(AppModel.probeFullDiskAccess(home: home.path))

        chmod(mail.path, 0)
        defer { chmod(mail.path, S_IRWXU) }
        XCTAssertFalse(AppModel.probeFullDiskAccess(home: home.path))
    }

    @MainActor private struct Fixture {
        let directory: URL
        let suite: String
        let defaults: UserDefaults
        let model: AppModel

        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("WhereTheGBs-selection-\(UUID())")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            suite = "WhereTheGBs-selection-\(UUID())"
            defaults = UserDefaults(suiteName: suite)!
            model = AppModel(databaseURL: directory.appendingPathComponent("test.sqlite"), defaults: defaults)
        }

        func addScan(daysAgo: Int, clouds: [String], engineVersion: Int = DiskScanner.engineVersion) throws -> UUID {
            let id = UUID()
            let date = Date().addingTimeInterval(Double(-daysAgo * 86400))
            let writer = try XCTUnwrap(model.database).createWriter()
            try writer.begin(ScanRecord(id: id, startedAt: date, finishedAt: nil, rootPath: "/fixture", volumeName: "Test", totalCapacity: 1_000_000, freeSpace: 500_000, status: .running, itemCount: 0, errorCount: 0, excludedCloudCount: 0, includedCloudProviders: clouds, hadFullDiskAccess: true, engineVersion: engineVersion))
            try writer.insert(StorageEntry(scanID: id, path: "/fixture", parentPath: nil, name: "fixture", kind: .directory, logicalSize: 500_000, allocatedSize: 500_000, modificationDate: date, isPackage: false, isHidden: false, readError: nil, previousAllocatedSize: nil))
            try writer.finish(scanID: id, status: .completed, itemCount: 1, errorCount: 0, excludedCloudCount: 0)
            return id
        }

        func cleanup() {
            defaults.removePersistentDomain(forName: suite)
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
