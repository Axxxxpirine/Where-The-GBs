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
            FileHandle.standardError.write(Data("MCP mode is not available yet.\n".utf8))
            exit(64)
        } else {
            WhereTheGBsApp.main()
        }
    }
}
