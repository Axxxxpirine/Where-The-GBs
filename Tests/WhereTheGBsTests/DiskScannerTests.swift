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
                errorCount: 0
            )
            try writer.begin(record)
            try writer.finish(scanID: record.id, status: .cancelled, itemCount: 10, errorCount: 0)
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
}
