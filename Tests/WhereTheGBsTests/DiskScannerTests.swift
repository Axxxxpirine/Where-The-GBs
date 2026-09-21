import Darwin
import Foundation
import XCTest
@testable import WhereTheGBs

final class DiskScannerTests: XCTestCase {
    func testScanBuildsDirectorySizesAndHistory() async throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsTests-\(UUID().uuidString)", isDirectory: true)
        let root = temporary.appendingPathComponent("Root", isDirectory: true)
        let nested = root.appendingPathComponent("Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 4_096).write(to: nested.appendingPathComponent("sample.bin"))
        defer { try? FileManager.default.removeItem(at: temporary) }

        let database = try StorageDatabase(url: temporary.appendingPathComponent("test.sqlite"))
        let scanner = DiskScanner(database: database, minimumRecordedFileSize: 0)
        let scanID = try await scanner.scan(rootURL: root) { _ in }

        let scans = try database.scans()
        XCTAssertEqual(scans.count, 1)
        XCTAssertEqual(scans.first?.status, .completed)

        let roots = try database.children(scanID: scanID, parentPath: nil, comparedWith: nil)
        XCTAssertEqual(roots.count, 1)
        let rootEntry = try XCTUnwrap(roots.first)
        XCTAssertGreaterThanOrEqual(rootEntry.logicalSize, 4_096)

        let children = try database.children(scanID: scanID, parentPath: rootEntry.path, comparedWith: nil)
        XCTAssertEqual(children.map(\.name), ["Nested"])
        let nestedEntry = try XCTUnwrap(children.first)
        XCTAssertGreaterThanOrEqual(nestedEntry.logicalSize, 4_096)
        XCTAssertEqual(children.reduce(Int64(0)) { $0 + $1.allocatedSize }, rootEntry.allocatedSize)
    }

    func testComparisonFindsGrowth() async throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsTests-\(UUID().uuidString)", isDirectory: true)
        let root = temporary.appendingPathComponent("Root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("growing.dat")
        try Data(repeating: 1, count: 1_024).write(to: file)
        defer { try? FileManager.default.removeItem(at: temporary) }

        let database = try StorageDatabase(url: temporary.appendingPathComponent("test.sqlite"))
        let scanner = DiskScanner(database: database, minimumRecordedFileSize: 0)
        let first = try await scanner.scan(rootURL: root) { _ in }
        try Data(repeating: 1, count: 16_384).write(to: file)
        let second = try await scanner.scan(rootURL: root) { _ in }

        let changes = try database.largestChanges(currentScanID: second, previousScanID: first)
        let fileChange = try XCTUnwrap(changes.first { $0.name == file.lastPathComponent })
        XCTAssertGreaterThan(fileChange.delta, 0)
    }

    func testCancelledHistoryIsRemovedWhenDatabaseReopens() throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let url = temporary.appendingPathComponent("test.sqlite")

        do {
            let database = try StorageDatabase(url: url)
            let writer = try database.createWriter()
            let record = ScanRecord(
                id: UUID(),
                startedAt: Date(),
                finishedAt: nil,
                rootPath: temporary.path,
                volumeName: "Test",
                totalCapacity: 0,
                freeSpace: 0,
                status: .running,
                itemCount: 0,
                errorCount: 0,
                excludedCloudCount: 0,
                includedCloudProviders: [],
                hadFullDiskAccess: true
            )
            try writer.begin(record)
            try writer.finish(
                scanID: record.id,
                status: .cancelled,
                itemCount: 10,
                errorCount: 0,
                excludedCloudCount: 0
            )
            XCTAssertEqual(try database.scans().count, 1)
        }

        let reopened = try StorageDatabase(url: url)
        XCTAssertTrue(try reopened.scans().isEmpty)
    }

    func testSmallFilesAreCountedWithoutBeingStoredIndividually() async throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsTests-\(UUID().uuidString)", isDirectory: true)
        let root = temporary.appendingPathComponent("Root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4_096).write(to: root.appendingPathComponent("small.dat"))
        defer { try? FileManager.default.removeItem(at: temporary) }

        let database = try StorageDatabase(url: temporary.appendingPathComponent("test.sqlite"))
        let scanner = DiskScanner(database: database)
        let scanID = try await scanner.scan(rootURL: root) { _ in }
        let roots = try database.children(scanID: scanID, parentPath: nil, comparedWith: nil)
        let rootEntry = try XCTUnwrap(roots.first)
        XCTAssertGreaterThan(rootEntry.allocatedSize, 0)
        XCTAssertTrue(try database.children(scanID: scanID, parentPath: rootEntry.path, comparedWith: nil).isEmpty)
    }

    func testSmallDirectoriesAreCountedWithoutBeingStoredIndividually() async throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsTests-\(UUID().uuidString)", isDirectory: true)
        let root = temporary.appendingPathComponent("Root", isDirectory: true)
        let nested = root.appendingPathComponent("Small/Nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 4_096).write(to: nested.appendingPathComponent("small.dat"))
        defer { try? FileManager.default.removeItem(at: temporary) }

        let database = try StorageDatabase(url: temporary.appendingPathComponent("test.sqlite"))
        let scanner = DiskScanner(database: database)
        let scanID = try await scanner.scan(rootURL: root) { _ in }
        let rootEntry = try XCTUnwrap(database.children(scanID: scanID, parentPath: nil, comparedWith: nil).first)

        XCTAssertGreaterThan(rootEntry.allocatedSize, 0)
        XCTAssertTrue(try database.children(scanID: scanID, parentPath: rootEntry.path, comparedWith: nil).isEmpty)
    }

    func testCloudProvidersCanBeSelectedIndividually() async throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsTests-\(UUID().uuidString)", isDirectory: true)
        let root = temporary.appendingPathComponent("Root", isDirectory: true)
        let cloudRoot = root.appendingPathComponent("Users/Test/Library/CloudStorage", isDirectory: true)
        let included = cloudRoot.appendingPathComponent("IncludedDrive", isDirectory: true)
        let excluded = cloudRoot.appendingPathComponent("ExcludedDrive", isDirectory: true)
        try FileManager.default.createDirectory(at: included, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: excluded, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 16_384).write(to: included.appendingPathComponent("included.dat"))
        try Data(repeating: 2, count: 16_384).write(to: excluded.appendingPathComponent("excluded.dat"))
        defer { try? FileManager.default.removeItem(at: temporary) }

        let database = try StorageDatabase(url: temporary.appendingPathComponent("test.sqlite"))
        let scanner = DiskScanner(database: database, minimumRecordedFileSize: 0)
        let options = DiskScanner.Options(includedCloudProviders: ["IncludedDrive"])
        let scanID = try await scanner.scan(rootURL: root, options: options) { _ in }
        let scan = try XCTUnwrap(database.scans().first)
        XCTAssertEqual(scan.excludedCloudCount, 1)
        XCTAssertEqual(scan.includedCloudProviders, ["IncludedDrive"])
        XCTAssertTrue(scan.hadFullDiskAccess)

        let canonicalCloudPath = scan.rootPath + "/Users/Test/Library/CloudStorage"
        let includedEntries = try database.children(
            scanID: scanID,
            parentPath: canonicalCloudPath + "/IncludedDrive",
            comparedWith: nil
        )
        XCTAssertEqual(includedEntries.map(\.name), ["included.dat"])

        let cloudEntries = try database.children(
            scanID: scanID,
            parentPath: canonicalCloudPath,
            comparedWith: nil
        )
        XCTAssertEqual(cloudEntries.first(where: { $0.name == "ExcludedDrive" })?.kind, .excludedCloud)
    }

    func testUnreadableSiblingDoesNotAbsorbFollowingDirectorySizes() async throws {
        let temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsTests-\(UUID().uuidString)", isDirectory: true)
        let root = temporary.appendingPathComponent("Root", isDirectory: true)
        let unreadable = root.appendingPathComponent("A-unreadable", isDirectory: true)
        let readable = root.appendingPathComponent("B-readable", isDirectory: true)
        try FileManager.default.createDirectory(at: unreadable, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: readable, withIntermediateDirectories: true)
        try Data(repeating: 1, count: 16_384).write(to: unreadable.appendingPathComponent("hidden.dat"))
        try Data(repeating: 2, count: 32_768).write(to: readable.appendingPathComponent("visible.dat"))
        chmod(unreadable.path, 0)
        defer {
            chmod(unreadable.path, S_IRWXU)
            try? FileManager.default.removeItem(at: temporary)
        }

        let database = try StorageDatabase(url: temporary.appendingPathComponent("test.sqlite"))
        let scanner = DiskScanner(database: database, minimumRecordedFileSize: 0)
        let scanID = try await scanner.scan(rootURL: root) { _ in }
        let rootEntry = try XCTUnwrap(database.children(scanID: scanID, parentPath: nil, comparedWith: nil).first)
        let children = try database.children(scanID: scanID, parentPath: rootEntry.path, comparedWith: nil)
        let readableEntry = try XCTUnwrap(children.first { $0.name == "B-readable" })
        XCTAssertGreaterThan(readableEntry.allocatedSize, 0)
        XCTAssertEqual(children.reduce(Int64(0)) { $0 + $1.allocatedSize }, rootEntry.allocatedSize)
    }
}
