import Foundation

/// One binary, three modes. Only explicit flags leave the interface: macOS and Xcode
/// sometimes pass their own arguments (`-psn_…`, `-NSDocumentRevisionsDebugMode`).
@main
enum Entry {
    static func main() {
        let arguments = CommandLine.arguments
        if arguments.contains("--background-scan") {
            guard let index = arguments.firstIndex(of: "--job"),
                  arguments.indices.contains(index + 1),
                  let jobID = UUID(uuidString: arguments[index + 1]) else {
                FileHandle.standardError.write(Data("--background-scan needs --job <uuid>\n".utf8))
                exit(64)
            }
            BackgroundScan.run(jobID: jobID)
        } else if arguments.contains("--mcp") {
            runMCPServer()
        } else {
            WhereTheGBsApp.main()
        }
    }

    private static func runMCPServer() -> Never {
        do {
            let tools = MCPTools(databaseURL: try StorageDatabase.defaultURL(), launcher: OpenScanLauncher())
            let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"
            MCPServer(tools: tools, version: version).run()
        } catch {
            FileHandle.standardError.write(Data("Where The GBs? MCP: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }
}
