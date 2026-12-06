import AppKit
import Foundation

/// `--background-scan --job <uuid>`: a windowless scan started by the MCP server
/// through LaunchServices (`open`), so that macOS applies the app's Full Disk Access
/// instead of the agent's. It quits when the scan ends.
enum BackgroundScan {
    static let missingAccessFailure = "fullDiskAccessMissing"

    static func run(jobID: UUID) -> Never {
        let app = NSApplication.shared
        // No Dock icon, no menu bar, no window.
        app.setActivationPolicy(.prohibited)
        let delegate = Delegate(jobID: jobID)
        app.delegate = delegate
        app.run()
        exit(0)
    }

    private final class Delegate: NSObject, NSApplicationDelegate {
        private let jobID: UUID
        private var signalSource: DispatchSourceSignal?

        init(jobID: UUID) {
            self.jobID = jobID
        }

        func applicationDidFinishLaunching(_ notification: Notification) {
            Task { @MainActor in
                await scan()
                NSApp.terminate(nil)
            }
        }

        /// The user opened the app while it scans. LaunchServices sends that to this
        /// copy and makes it a regular app again: show the interface in a new copy (or
        /// the one already open), then go back to having no icon.
        func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
            let me = ProcessInfo.processInfo.processIdentifier
            let interface = NSRunningApplication
                .runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "")
                .first { $0.processIdentifier != me && $0.activationPolicy == .regular }
            if let interface {
                interface.activate()
            } else {
                let configuration = NSWorkspace.OpenConfiguration()
                configuration.createsNewApplicationInstance = true
                NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: configuration)
            }
            DispatchQueue.main.async { NSApp.setActivationPolicy(.prohibited) }
            return false
        }

        @MainActor
        private func scan() async {
            do {
                let database = try StorageDatabase(url: StorageDatabase.defaultURL())
                let directory = database.url.deletingLastPathComponent()
                guard AppModel.probeFullDiskAccess() else {
                    reportMissingAccess(in: directory)
                    return
                }
                // macOS ends apps with SIGTERM (logout, shutdown): stop the scan cleanly.
                signal(SIGTERM, SIG_IGN)
                let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
                let jobID = jobID
                source.setEventHandler {
                    try? ScanCancelRequest(directory: directory).request(jobID: jobID)
                }
                source.resume()
                signalSource = source
                let options = ScanSettings.options(defaults: .standard, hasFullDiskAccess: true)
                // Maintenance after the previous scan may still hold the history for a moment.
                _ = try await ScanJob(database: database, jobID: jobID, origin: .agent, lockWait: 15).run(options: options)
            } catch {
                // The status file already says why, or another scan holds the lock.
                FileHandle.standardError.write(Data("Where The GBs? background scan: \(error.localizedDescription)\n".utf8))
            }
        }

        private func reportMissingAccess(in directory: URL) {
            guard let lock = try? ScanLock.tryAcquire(in: directory) else { return }
            defer { lock.release() }
            let now = Date()
            try? ScanStatusStore(directory: directory).write(ScanStatus(
                jobID: jobID, origin: .agent, state: .failed, startedAt: now, updatedAt: now, finishedAt: now,
                itemCount: 0, bytesSeen: 0, errorCount: 0, scanID: nil, failure: BackgroundScan.missingAccessFailure
            ))
        }
    }
}
