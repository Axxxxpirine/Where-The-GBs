import Foundation

protocol ScanLaunching {
    func launch(jobID: UUID) throws
}

/// Starts `--background-scan` through LaunchServices. Launched by `open`, the app is
/// its own responsible process, so macOS applies its Full Disk Access; launched
/// directly by the agent, it would inherit the agent's permissions instead.
struct OpenScanLauncher: ScanLaunching {
    struct LaunchError: LocalizedError {
        let errorDescription: String?
    }

    /// The `.app` that contains this executable, symbolic links resolved.
    static func applicationBundle() -> URL? {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        let bundle = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return bundle.pathExtension == "app" ? bundle : nil
    }

    func launch(jobID: UUID) throws {
        guard let bundle = Self.applicationBundle() else {
            throw LaunchError(errorDescription: "Scanning needs the installed app: run the MCP server from Where The GBs.app/Contents/MacOS/WhereTheGBs.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = ["-n", "-g", "-j", bundle.path, "--args", "--background-scan", "--job", jobID.uuidString]
        // stdout belongs to JSON-RPC.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw LaunchError(errorDescription: "macOS could not start the background scan (open exited with \(process.terminationStatus)).")
        }
    }
}
