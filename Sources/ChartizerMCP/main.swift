import Foundation
import Darwin

// chartizer-mcp: MCP server (JSON-RPC 2.0 over stdio, one message per line) that forwards tool calls to a running
// Chartizer through its local control socket. Turn on Settings > "Allow AI control (MCP)" in the app first.
// The tool list comes from the app, so every app command is available without changes here.
// CHARTIZER_SOCKET overrides the socket path (default: ~/Library/Application Support/Chartizer/control.sock).
// CHARTIZER_DATA_DIR=<dir> (a test copy's data folder, scripts/test-copy.sh) uses <dir>/control.sock.

let socketPath: String = {
    let env = ProcessInfo.processInfo.environment
    if let p = env["CHARTIZER_SOCKET"], !p.isEmpty { return p }
    if let d = env["CHARTIZER_DATA_DIR"], !d.isEmpty {
        return URL(fileURLWithPath: d, isDirectory: true).standardizedFileURL.appendingPathComponent("control.sock").path
    }
    let base: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    return base.appendingPathComponent("Chartizer/control.sock").path
}()

struct BridgeError: Error { let message: String }

/// One request to the app: send a JSON line, read a JSON line back.
func callApp(_ request: [String: Any]) throws -> [String: Any] {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw BridgeError(message: "socket() failed") }
    defer { close(fd) }
    var addr = sockaddr_un(); addr.sun_family = sa_family_t(AF_UNIX)
    let bytes = Array(socketPath.utf8)
    guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw BridgeError(message: "Socket path too long") }
    withUnsafeMutableBytes(of: &addr.sun_path) { p in for (i, b) in bytes.enumerated() { p[i] = b }; p[bytes.count] = 0 }
    let r = withUnsafePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    guard r == 0 else {
        throw BridgeError(message: "Chartizer isn't reachable. Open Chartizer and turn on Settings > \"Allow AI control (MCP)\".")
    }
    var out = try JSONSerialization.data(withJSONObject: request); out.append(10)
    try out.withUnsafeBytes { p in
        var off = 0
        while off < out.count {
            let w = write(fd, p.baseAddress! + off, out.count - off)
            if w <= 0 { throw BridgeError(message: "Write to Chartizer failed") }
            off += w
        }
    }
    var buf = Data(), chunk = [UInt8](repeating: 0, count: 65536)
    while !buf.contains(10) {
        let n = read(fd, &chunk, chunk.count)
        if n <= 0 { break }
        buf.append(contentsOf: chunk[0..<n])
    }
    guard let line = buf.split(separator: 10).first,
          let obj = try JSONSerialization.jsonObject(with: Data(line)) as? [String: Any] else { throw BridgeError(message: "No answer from Chartizer") }
    return obj
}

func send(_ msg: [String: Any]) {
    guard var d = try? JSONSerialization.data(withJSONObject: msg, options: [.withoutEscapingSlashes]) else { return }
    d.append(10)
    FileHandle.standardOutput.write(d)
}

func reply(_ id: Any, result: Any) { send(["jsonrpc": "2.0", "id": id, "result": result]) }
func replyError(_ id: Any, _ code: Int, _ message: String) { send(["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]) }

func toolText(_ text: String, isError: Bool = false) -> [String: Any] {
    ["content": [["type": "text", "text": text]], "isError": isError]
}

func handle(_ msg: [String: Any]) {
    let method = msg["method"] as? String ?? ""
    guard let id = msg["id"], !(id is NSNull) else { return }   // notifications need no answer
    let params = msg["params"] as? [String: Any] ?? [:]
    switch method {
    case "initialize":
        let version = params["protocolVersion"] as? String ?? "2025-06-18"
        reply(id, result: ["protocolVersion": version, "capabilities": ["tools": ["listChanged": false]],
                           "serverInfo": ["name": "chartizer", "version": "0.1"],
                           "instructions": "Controls the Chartizer charting app on this Mac. Start with get_state to see what's on screen; every change shows a toast in the app and can be reverted with undo."])
    case "ping":
        reply(id, result: [String: Any]())
    case "tools/list":
        do {
            let r = try callApp(["command": "list"])
            let tools = (r["result"] as? [[String: Any]] ?? []).map { t -> [String: Any] in
                var o: [String: Any] = ["name": t["name"] ?? "", "description": t["description"] ?? "", "inputSchema": t["inputSchema"] ?? ["type": "object"]]
                o["annotations"] = ["readOnlyHint": !((t["mutates"] as? Bool) ?? true)]
                return o
            }
            reply(id, result: ["tools": tools])
        } catch let e as BridgeError {
            // Keep the client working when the app is closed: no tools until it's reachable.
            FileHandle.standardError.write(Data((e.message + "\n").utf8))
            reply(id, result: ["tools": [Any]()])
        } catch { replyError(id, -32603, "\(error)") }
    case "tools/call":
        let name = params["name"] as? String ?? ""
        let args = params["arguments"] as? [String: Any] ?? [:]
        do {
            let r = try callApp(["command": name, "args": args])
            guard (r["ok"] as? Bool) == true else { reply(id, result: toolText(r["error"] as? String ?? "Failed", isError: true)); return }
            let result = r["result"] ?? NSNull()
            if let o = result as? [String: Any], let png = o["image_png_base64"] as? String {
                reply(id, result: ["content": [["type": "image", "data": png, "mimeType": "image/png"]]])
                return
            }
            let d = (try? JSONSerialization.data(withJSONObject: result, options: [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes])) ?? Data()
            reply(id, result: toolText(String(decoding: d, as: UTF8.self)))
        } catch let e as BridgeError {
            reply(id, result: toolText(e.message, isError: true))
        } catch { reply(id, result: toolText("\(error)", isError: true)) }
    default:
        replyError(id, -32601, "Method not found: \(method)")
    }
}

setvbuf(stdout, nil, _IONBF, 0)
while let line = readLine(strippingNewline: true) {
    if line.trimmingCharacters(in: .whitespaces).isEmpty { continue }
    guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) else {
        send(["jsonrpc": "2.0", "id": NSNull(), "error": ["code": -32700, "message": "Parse error"]]); continue
    }
    if let batch = obj as? [[String: Any]] { batch.forEach(handle) } else if let m = obj as? [String: Any] { handle(m) }
}
