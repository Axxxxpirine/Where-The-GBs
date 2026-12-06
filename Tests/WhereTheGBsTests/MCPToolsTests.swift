import Foundation
import XCTest
@testable import WhereTheGBs

final class MCPToolsTests: XCTestCase {
    private var directory: URL!
    private var databaseURL: URL { directory.appendingPathComponent("history.sqlite") }

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("WhereTheGBsMCP-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Writes a running status for the job it receives, like the real background scan.
    private final class FakeLauncher: ScanLaunching {
        let directory: URL?
        private(set) var launched: [UUID] = []

        init(writingStatusIn directory: URL?) {
            self.directory = directory
        }

        func launch(jobID: UUID) throws {
            launched.append(jobID)
            guard let directory else { return }
            try ScanStatusStore(directory: directory).write(ScanStatus(
                jobID: jobID, origin: .agent, state: .running, startedAt: Date(), updatedAt: Date(), finishedAt: nil,
                itemCount: 0, bytesSeen: 0, errorCount: 0, scanID: nil, failure: nil
            ))
        }
    }

    private func tools(launcher: ScanLaunching? = nil, startTimeout: TimeInterval = 2) -> MCPTools {
        MCPTools(
            databaseURL: databaseURL,
            launcher: launcher ?? FakeLauncher(writingStatusIn: directory),
            startTimeout: startTimeout,
            volumeURL: directory,
            home: "/Users/alex"
        )
    }

    private func call(_ tools: MCPTools, _ name: String, _ arguments: [String: Any] = [:]) async throws -> (json: [String: Any], isError: Bool, text: String) {
        let result = await tools.call(name: name, arguments: arguments)
        let json = (try? JSONSerialization.jsonObject(with: Data(result.text.utf8)) as? [String: Any]) ?? [:]
        return (json, result.isError, result.text)
    }

    @discardableResult
    private func addScan(
        startedAt: TimeInterval,
        sizes: [String: Int64],
        clouds: [String] = []
    ) throws -> UUID {
        let database = try StorageDatabase(url: databaseURL)
        let id = UUID()
        let writer = try database.createWriter()
        try writer.begin(ScanRecord(
            id: id, startedAt: Date(timeIntervalSince1970: startedAt), finishedAt: nil, rootPath: "/R", volumeName: "Disque",
            totalCapacity: 10_000, freeSpace: 4_000, status: .running, itemCount: 0, errorCount: 0,
            excludedCloudCount: 0, includedCloudProviders: clouds, hadFullDiskAccess: true
        ))
        var all = sizes
        all["/R"] = all["/R"] ?? sizes.filter { ($0.key as NSString).deletingLastPathComponent == "/R" }.values.reduce(0, +)
        for (path, size) in all {
            let parent = path == "/R" ? nil : (path as NSString).deletingLastPathComponent
            try writer.insert(StorageEntry(
                scanID: id, path: path, parentPath: parent, name: (path as NSString).lastPathComponent,
                kind: path.hasSuffix(".bin") ? .file : .directory, logicalSize: size, allocatedSize: size,
                modificationDate: nil, isPackage: false, isHidden: false, readError: nil, previousAllocatedSize: nil
            ))
        }
        try writer.finish(scanID: id, status: .completed, itemCount: all.count, errorCount: 0, excludedCloudCount: 0)
        return id
    }

    func testListSnapshotsOnMissingHistoryIsEmpty() async throws {
        let result = try await call(tools(), "list_snapshots")
        XCTAssertFalse(result.isError)
        XCTAssertEqual((result.json["snapshots"] as? [Any])?.count, 0)
        XCTAssertNotNil(result.json["currentVolume"] as? [String: Any])
        XCTAssertFalse(FileManager.default.fileExists(atPath: databaseURL.path))

        let compare = try await call(tools(), "compare_snapshots")
        XCTAssertTrue(compare.isError)
        XCTAssertTrue(compare.text.contains("first scan"), compare.text)
    }

    func testStartScanTwiceReportsAlreadyRunning() async throws {
        let launcher = FakeLauncher(writingStatusIn: directory)
        let running = UUID()
        try ScanStatusStore(directory: directory).write(ScanStatus(
            jobID: running, origin: .app, state: .running, startedAt: Date(), updatedAt: Date(), finishedAt: nil,
            itemCount: 1, bytesSeen: 1, errorCount: 0, scanID: nil, failure: nil
        ))
        let lock = try XCTUnwrap(ScanLock.tryAcquire(in: directory))
        defer { lock.release() }
        let result = try await call(tools(launcher: launcher), "start_scan")
        XCTAssertEqual((result.json["status"] as? [String: Any])?["jobID"] as? String, running.uuidString)
        XCTAssertFalse(result.isError)
        XCTAssertEqual(result.json["started"] as? Bool, false)
        XCTAssertEqual(result.json["reason"] as? String, "alreadyRunning")
        XCTAssertTrue(launcher.launched.isEmpty)
    }

    func testStartScanWaitsForItsOwnStatus() async throws {
        try ScanStatusStore(directory: directory).write(ScanStatus(
            jobID: UUID(), origin: .agent, state: .completed, startedAt: Date(), updatedAt: Date(), finishedAt: Date(),
            itemCount: 5, bytesSeen: 5, errorCount: 0, scanID: UUID(), failure: nil
        ))
        let launcher = FakeLauncher(writingStatusIn: directory)
        let started = try await call(tools(launcher: launcher), "start_scan")
        XCTAssertEqual(started.json["started"] as? Bool, true)
        XCTAssertEqual(started.json["jobID"] as? String, launcher.launched.first?.uuidString)

        let silent = FakeLauncher(writingStatusIn: nil)
        let tools = tools(launcher: silent, startTimeout: 0.3)
        let pending = try await call(tools, "start_scan")
        XCTAssertFalse(pending.isError, "A slow first launch is not a failure")
        XCTAssertEqual(pending.json["started"] as? Bool, false)
        XCTAssertEqual(pending.json["pending"] as? Bool, true)
        let jobID = try XCTUnwrap(pending.json["jobID"] as? String)
        XCTAssertEqual(silent.launched.map(\.uuidString), [jobID])
        let status = try await call(tools, "scan_status", ["job_id": jobID])
        XCTAssertEqual(status.json["state"] as? String, "starting")
    }

    func testMaintenanceIsNotReportedAsAScan() async throws {
        let old = UUID()
        try ScanStatusStore(directory: directory).write(ScanStatus(
            jobID: UUID(), origin: .agent, state: .completed, startedAt: Date(), updatedAt: Date(), finishedAt: Date(),
            itemCount: 5, bytesSeen: 5, errorCount: 0, scanID: old, failure: nil
        ))
        let maintenance = try XCTUnwrap(ScanLock.tryAcquire(in: directory))
        let status = try await call(tools(), "scan_status")
        XCTAssertEqual(status.json["state"] as? String, "busy")
        XCTAssertNil(status.json["scanID"], "An old snapshot must not look like the result of a scan in progress")

        let launcher = FakeLauncher(writingStatusIn: directory)
        let busy = try await call(tools(launcher: launcher, startTimeout: 0.3), "start_scan")
        XCTAssertEqual(busy.json["started"] as? Bool, false)
        XCTAssertEqual(busy.json["reason"] as? String, "historyBusy")
        XCTAssertTrue(launcher.launched.isEmpty)

        DispatchQueue.global().asyncAfter(deadline: .now() + 0.3) { maintenance.release() }
        let started = try await call(tools(launcher: launcher, startTimeout: 3), "start_scan")
        XCTAssertEqual(started.json["started"] as? Bool, true, started.text)
        XCTAssertEqual(launcher.launched.count, 1)
    }

    func testCompareDefaultsToLatestAndRefusesIncompatiblePairs() async throws {
        let oldest = try addScan(startedAt: 100, sizes: ["/R/a": 900, "/R/b": 10])
        let otherClouds = try addScan(startedAt: 200, sizes: ["/R/a": 100], clouds: ["Drive"])
        let latest = try addScan(startedAt: 300, sizes: ["/R/a": 100, "/R/b": 500])

        let result = try await call(tools(), "compare_snapshots")
        XCTAssertFalse(result.isError, result.text)
        XCTAssertEqual((result.json["current"] as? [String: Any])?["id"] as? String, latest.uuidString)
        XCTAssertEqual((result.json["reference"] as? [String: Any])?["id"] as? String, oldest.uuidString)
        let changes = try XCTUnwrap(result.json["changes"] as? [[String: Any]])
        XCTAssertEqual(changes.first?["path"] as? String, "/R/a")
        XCTAssertEqual(changes.first?["deltaBytes"] as? Int, -800)
        XCTAssertNotNil(result.json["notes"] as? [String])

        let increases = try await call(tools(), "compare_snapshots", ["direction": "increases", "limit": 1])
        XCTAssertEqual((increases.json["changes"] as? [[String: Any]])?.first?["path"] as? String, "/R/b")

        let incompatible = try await call(tools(), "compare_snapshots", ["current": latest.uuidString, "reference": otherClouds.uuidString])
        XCTAssertTrue(incompatible.isError)
        XCTAssertTrue(incompatible.text.contains("cloud"), incompatible.text)

        let reversed = try await call(tools(), "compare_snapshots", ["current": oldest.uuidString, "reference": latest.uuidString])
        XCTAssertTrue(reversed.isError)
        XCTAssertTrue(reversed.text.contains("earlier"), reversed.text)
    }

    func testListFolderNormalizesPathsAndHidesPrivateContent() async throws {
        try addScan(startedAt: 100, sizes: [
            "/R/Users": 1_500,
            "/R/Users/alex": 1_500,
            "/R/Users/alex/Library": 1_500,
            "/R/Users/alex/Library/Messages": 1_000,
            "/R/Users/alex/Library/Caches": 400,
            "/R/Users/alex/Library/Logs": 100
        ])
        let tools = tools()
        let short = try await call(tools, "list_folder", ["path": "~/Library/"])
        let full = try await call(tools, "list_folder", ["path": "/R/Users/alex/Library"])
        XCTAssertFalse(short.isError, short.text)
        XCTAssertEqual((short.json["folder"] as? [String: Any])?["path"] as? String, "/R/Users/alex/Library")
        XCTAssertEqual((full.json["folder"] as? [String: Any])?["path"] as? String, "/R/Users/alex/Library")
        XCTAssertEqual((short.json["rows"] as? [[String: Any]])?.first?["name"] as? String, "Messages")

        let limited = try await call(tools, "list_folder", ["path": "~/Library", "limit": 1])
        XCTAssertEqual(limited.json["truncated"] as? Bool, true)
        XCTAssertEqual(limited.json["totalCount"] as? Int, 3)

        let messages = try await call(tools, "list_folder", ["path": "~/Library/Messages"])
        XCTAssertEqual(messages.json["isPrivate"] as? Bool, true)
        let rows = try XCTUnwrap(messages.json["rows"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["kind"] as? String, "aggregate")

        let root = try await call(tools, "list_folder")
        XCTAssertEqual((root.json["rows"] as? [[String: Any]])?.first?["path"] as? String, "/R/Users")

        let missing = try await call(tools, "list_folder", ["path": "/nowhere"])
        XCTAssertTrue(missing.isError)
        XCTAssertTrue(missing.text.contains("not recorded"), missing.text)
    }

    func testScanStatusReportsInterrupted() async throws {
        let job = UUID()
        try ScanStatusStore(directory: directory).write(ScanStatus(
            jobID: job, origin: .agent, state: .running, startedAt: Date(), updatedAt: Date(), finishedAt: nil,
            itemCount: 3, bytesSeen: 3, errorCount: 0, scanID: nil, failure: nil
        ))
        let status = try await call(tools(), "scan_status")
        XCTAssertEqual(status.json["state"] as? String, "interrupted")
        XCTAssertEqual(status.json["suggestedPollIntervalSeconds"] as? Int, 5)

        let other = try await call(tools(), "scan_status", ["job_id": UUID().uuidString])
        XCTAssertEqual(other.json["state"] as? String, "unknown")

        let cancel = try await call(tools(), "cancel_scan")
        XCTAssertEqual(cancel.json["cancelRequested"] as? Bool, false)
    }
}
