import Foundation
import XCTest
@testable import WhereTheGBs

final class FolderListingTests: XCTestCase {
    func testNormalizeAcceptsHomeVolumeAndTrailingSlash() {
        let root = "/System/Volumes/Data"
        let expected = "/System/Volumes/Data/Users/alex/Library"
        XCTAssertEqual(FolderListing.normalize("~/Library", rootPath: root, home: "/Users/alex"), expected)
        XCTAssertEqual(FolderListing.normalize("/Users/alex/Library/", rootPath: root, home: "/Users/alex"), expected)
        XCTAssertEqual(FolderListing.normalize(" /System/Volumes/Data/Users/alex/Library ", rootPath: root, home: "/Users/alex"), expected)
        XCTAssertEqual(FolderListing.normalize("", rootPath: root, home: "/Users/alex"), root)
        XCTAssertEqual(FolderListing.normalize("/", rootPath: root, home: "/Users/alex"), root)
        XCTAssertEqual(FolderListing.normalize("/Users/alex", rootPath: "/", home: "/Users/alex"), "/Users/alex")
    }

    func testRowsSummarizePrivateFoldersWithoutNames() {
        let scanID = UUID()
        let messages = StorageEntry(
            scanID: scanID, path: "/R/Users/alex/Library/Messages", parentPath: "/R/Users/alex/Library", name: "Messages",
            kind: .directory, logicalSize: 500, allocatedSize: 500, modificationDate: nil,
            isPackage: false, isHidden: false, readError: nil, previousAllocatedSize: nil
        )
        let rows = FolderListing.rows(of: messages, current: [], removed: [])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.kind, .aggregate)
        XCTAssertEqual(rows.first?.allocatedSize, 500)
        XCTAssertEqual(rows.first?.name, "Personal content, not itemized")
    }

    func testOptionsMatchTheInterfaceSelection() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("WhereTheGBsHome-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        for name in ["A", "B"] {
            try FileManager.default.createDirectory(
                at: home.appendingPathComponent("Library/CloudStorage/\(name)"), withIntermediateDirectories: true
            )
        }
        let suite = "WhereTheGBsTests-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }

        defaults.set(true, forKey: "scanCloudStorage")
        XCTAssertEqual(ScanSettings.options(defaults: defaults, home: home.path, hasFullDiskAccess: true).includedCloudProviders, ["A", "B"])
        XCTAssertEqual(defaults.stringArray(forKey: "selectedCloudProviders"), ["A", "B"], "A first run selects every provider, like the interface")

        defaults.set(["A", "C"], forKey: "selectedCloudProviders")
        XCTAssertEqual(ScanSettings.options(defaults: defaults, home: home.path, hasFullDiskAccess: true).includedCloudProviders, ["A"])

        defaults.set(false, forKey: "scanCloudStorage")
        let options = ScanSettings.options(defaults: defaults, home: home.path, hasFullDiskAccess: false)
        XCTAssertEqual(options.includedCloudProviders, [])
        XCTAssertFalse(options.hasFullDiskAccess)
    }
}
