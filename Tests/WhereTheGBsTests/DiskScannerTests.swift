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

final class DiskScannerRegressionTests: XCTestCase {
    private var temporary: URL!
    private var root: URL!

    override func setUpWithError() throws {
        temporary = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsTests-\(UUID().uuidString)", isDirectory: true)
        root = temporary.appendingPathComponent("Root", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporary)
    }

    private func makeDatabase() throws -> StorageDatabase {
        try StorageDatabase(url: temporary.appendingPathComponent("test.sqlite"))
    }

    private func write(_ bytes: Int, to relativePath: String) throws -> URL {
        let url = root.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((0..<bytes).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) }).write(to: url)
        return url
    }

    private func allocatedSize(of url: URL) -> Int64 {
        var info = stat()
        lstat(url.path, &info)
        return Int64(info.st_blocks) * 512
    }

    func testCancelledScanLeavesNoHistory() async throws {
        _ = try write(4_096, to: "file.dat")
        let database = try makeDatabase()
        let scanner = DiskScanner(database: database, minimumRecordedFileSize: 0)
        let task = Task { () async throws -> UUID in
            withUnsafeCurrentTask { $0?.cancel() }
            return try await scanner.scan(rootURL: root) { _ in }
        }
        do {
            _ = try await task.value
            XCTFail("A cancelled scan must not complete")
        } catch is CancellationError {}
        XCTAssertTrue(try database.scans().isEmpty)
    }

    func testHardLinksAreCountedOnce() async throws {
        let original = try write(65_536, to: "original.dat")
        XCTAssertEqual(link(original.path, root.appendingPathComponent("link.dat").path), 0)
        let database = try makeDatabase()
        let scanID = try await DiskScanner(database: database, minimumRecordedFileSize: 0).scan(rootURL: root) { _ in }

        let rootEntry = try XCTUnwrap(database.children(scanID: scanID, parentPath: nil, comparedWith: nil).first)
        XCTAssertEqual(rootEntry.allocatedSize, allocatedSize(of: original))
    }

    func testPrivateFoldersKeepTheirSizeWithoutListingContent() async throws {
        _ = try write(65_536, to: "Users/Test/Library/Messages/Attachments/secret.jpg")
        let database = try makeDatabase()
        let scanID = try await DiskScanner(database: database, minimumRecordedFileSize: 0).scan(rootURL: root) { _ in }
        let scan = try XCTUnwrap(database.scans().first)
        let library = scan.rootPath + "/Users/Test/Library"

        let messages = try XCTUnwrap(database.children(scanID: scanID, parentPath: library, comparedWith: nil).first)
        XCTAssertEqual(messages.name, "Messages")
        XCTAssertGreaterThanOrEqual(messages.allocatedSize, 65_536)
        XCTAssertTrue(try database.children(scanID: scanID, parentPath: messages.path, comparedWith: nil).isEmpty)

        let rows = AppModel.children(of: messages, current: [], removed: [])
        XCTAssertEqual(rows.map(\.name), ["Personal content, not itemized"])
    }

    func testFileWithoutMetadataIsNotAnExpandableFolder() async throws {
        _ = try write(4_096, to: "Locked/file.dat")
        let locked = root.appendingPathComponent("Locked")
        chmod(locked.path, S_IRUSR)
        defer { chmod(locked.path, S_IRWXU) }
        let database = try makeDatabase()
        let scanID = try await DiskScanner(database: database, minimumRecordedFileSize: 0).scan(rootURL: root) { _ in }
        let rootEntry = try XCTUnwrap(database.children(scanID: scanID, parentPath: nil, comparedWith: nil).first)

        let file = try XCTUnwrap(database.children(scanID: scanID, parentPath: rootEntry.path + "/Locked", comparedWith: nil).first)
        XCTAssertEqual(file.kind, .other)
        XCTAssertFalse(file.canExpand)
        XCTAssertNotNil(file.readError)
    }

    func testClonesReportTheirSharedSpace() async throws {
        let original = try write(262_144, to: "original.mov")
        guard clonefile(original.path, root.appendingPathComponent("copy.mov").path, 0) == 0 else {
            throw XCTSkip("The temporary volume does not support APFS clones")
        }
        let database = try makeDatabase()
        let scanID = try await DiskScanner(database: database, minimumRecordedFileSize: 0).scan(rootURL: root) { _ in }
        let rootEntry = try XCTUnwrap(database.children(scanID: scanID, parentPath: nil, comparedWith: nil).first)
        let files = try database.children(scanID: scanID, parentPath: rootEntry.path, comparedWith: nil)

        XCTAssertEqual(files.count, 2)
        for file in files {
            XCTAssertEqual(file.sharedSize, file.allocatedSize, file.name)
        }
    }

    func testItemCrossingTheThresholdDoesNotFakeAVariation() async throws {
        let threshold: Int64 = 8_192
        let growing = try write(3_000, to: "grow.dat")
        let big = try write(65_536, to: "big.dat")
        _ = try write(2_000, to: "keep.dat")
        let database = try makeDatabase()
        let scanner = DiskScanner(database: database, minimumRecordedFileSize: threshold)
        let before = try await scanner.scan(rootURL: root) { _ in }
        _ = try write(12_000, to: "grow.dat")
        let bigAllocated = allocatedSize(of: big)
        try FileManager.default.removeItem(at: big)
        let after = try await scanner.scan(rootURL: root) { _ in }

        let changes = try database.largestChanges(currentScanID: after, previousScanID: before)
        XCTAssertEqual(changes.first { $0.name == growing.lastPathComponent }?.state, .added)
        XCTAssertEqual(try database.scans().first?.minimumRecordedSize, threshold)

        let rootEntry = try XCTUnwrap(database.children(scanID: after, parentPath: nil, comparedWith: before).first)
        let rows = AppModel.children(
            of: rootEntry,
            current: try database.children(scanID: after, parentPath: rootEntry.path, comparedWith: before),
            removed: try database.removedChildren(scanID: after, parentPath: rootEntry.path, previousScanID: before)
        )
        let removed = try XCTUnwrap(rows.first { $0.name == "big.dat" })
        XCTAssertTrue(removed.isRemoved)
        XCTAssertEqual(removed.delta, -bigAllocated)
        let remainder = try XCTUnwrap(rows.first { $0.kind == .aggregate })
        XCTAssertNil(remainder.delta, "Sizes moved across the threshold: the remainder cannot be compared")
    }

    func testRemainderVariationIsShownWhenEveryRowMatches() async throws {
        _ = try write(65_536, to: "big.dat")
        let small = try write(2_000, to: "small.dat")
        let smallBefore = allocatedSize(of: small)
        let database = try makeDatabase()
        // Allocation rounds to blocks: keep the small file well below the threshold.
        let scanner = DiskScanner(database: database, minimumRecordedFileSize: 16_384)
        let before = try await scanner.scan(rootURL: root) { _ in }
        _ = try write(7_000, to: "small.dat")
        let after = try await scanner.scan(rootURL: root) { _ in }

        let rootEntry = try XCTUnwrap(database.children(scanID: after, parentPath: nil, comparedWith: before).first)
        let rows = AppModel.children(
            of: rootEntry,
            current: try database.children(scanID: after, parentPath: rootEntry.path, comparedWith: before),
            removed: try database.removedChildren(scanID: after, parentPath: rootEntry.path, previousScanID: before)
        )
        let remainder = try XCTUnwrap(rows.first { $0.kind == .aggregate })
        XCTAssertEqual(remainder.allocatedSize, allocatedSize(of: small))
        XCTAssertEqual(remainder.delta, allocatedSize(of: small) - smallBefore)
    }

    func testExcludedCloudIsShownAsNotMeasured() {
        let entry = StorageEntry(
            scanID: UUID(), path: "/Users/Test/Library/CloudStorage/Drive", parentPath: "/Users/Test/Library/CloudStorage",
            name: "Drive", kind: .excludedCloud, logicalSize: 0, allocatedSize: 0, modificationDate: nil,
            isPackage: false, isHidden: false, readError: nil, previousAllocatedSize: nil
        )
        XCTAssertEqual(StorageStyle.size(of: entry), "Not measured")
    }
}
