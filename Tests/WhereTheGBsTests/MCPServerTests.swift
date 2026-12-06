import Foundation
import XCTest
@testable import WhereTheGBs

final class MCPServerTests: XCTestCase {
    private struct EchoTools: MCPToolProvider {
        var definitions: [[String: Any]] {
            [["name": "echo", "description": "Echo", "inputSchema": ["type": "object"]]]
        }

        func call(name: String, arguments: [String: Any]) async -> MCPToolResult {
            MCPToolResult(text: "called \(name)", isError: name != "echo")
        }
    }

    private let server = MCPServer(tools: EchoTools(), version: "9.9")

    private func response(_ line: String) async throws -> [String: Any] {
        let handled = await server.handle(line: line)
        let output = try XCTUnwrap(handled)
        XCTAssertFalse(output.contains("\n"), "One message per line")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any])
    }

    func testInitializeNegotiatesTheProtocolVersion() async throws {
        let known = try await response(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-03-26","capabilities":{}}}"#)
        let result = try XCTUnwrap(known["result"] as? [String: Any])
        XCTAssertEqual(result["protocolVersion"] as? String, "2025-03-26")
        let info = try XCTUnwrap(result["serverInfo"] as? [String: Any])
        XCTAssertEqual(info["name"] as? String, "where-the-gbs")
        XCTAssertEqual(info["version"] as? String, "9.9")
        XCTAssertNotNil((result["capabilities"] as? [String: Any])?["tools"])
        XCTAssertNotNil(result["instructions"] as? String)

        let unknown = try await response(#"{"jsonrpc":"2.0","id":2,"method":"initialize","params":{"protocolVersion":"1999-01-01"}}"#)
        XCTAssertEqual((unknown["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-06-18")
    }

    func testToolsCallWrapsTheResult() async throws {
        let list = try await response(#"{"jsonrpc":"2.0","id":"a","method":"tools/list"}"#)
        let tools = try XCTUnwrap((list["result"] as? [String: Any])?["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.first?["name"] as? String, "echo")

        let call = try await response(#"{"jsonrpc":"2.0","id":7,"method":"tools/call","params":{"name":"echo","arguments":{}}}"#)
        XCTAssertEqual(call["id"] as? Int, 7)
        let result = try XCTUnwrap(call["result"] as? [String: Any])
        let content = try XCTUnwrap(result["content"] as? [[String: Any]])
        XCTAssertEqual(content.first?["type"] as? String, "text")
        XCTAssertEqual(content.first?["text"] as? String, "called echo")
        XCTAssertEqual(result["isError"] as? Bool, false)

        let failing = try await response(#"{"jsonrpc":"2.0","id":8,"method":"tools/call","params":{"name":"other"}}"#)
        XCTAssertEqual((failing["result"] as? [String: Any])?["isError"] as? Bool, true)
    }

    func testErrorsFollowJSONRPC() async throws {
        let parse = try await response("{")
        XCTAssertEqual((parse["error"] as? [String: Any])?["code"] as? Int, -32700)
        XCTAssertTrue(parse["id"] is NSNull)

        let unknown = try await response(#"{"jsonrpc":"2.0","id":3,"method":"foo"}"#)
        XCTAssertEqual((unknown["error"] as? [String: Any])?["code"] as? Int, -32601)

        let missing = try await response(#"{"jsonrpc":"2.0","id":4,"method":"tools/call","params":{}}"#)
        XCTAssertEqual((missing["error"] as? [String: Any])?["code"] as? Int, -32602)

        let ping = try await response(#"{"jsonrpc":"2.0","id":5,"method":"ping"}"#)
        XCTAssertNotNil(ping["result"] as? [String: Any])

        let notification = await server.handle(line: #"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        XCTAssertNil(notification)
        let blank = await server.handle(line: "   ")
        XCTAssertNil(blank)
    }
}
