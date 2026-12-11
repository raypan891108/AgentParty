import Darwin
import Foundation

/// 交辦工具的 MCP 伺服器（stdio）。
///
/// claude 用 `--mcp-config` 啟動 `AgentParty --mcp-bridge`，這個行程只負責轉發：
/// 從 stdin 讀 JSON-RPC，把工具呼叫用 HTTP 轉給正在執行的 AgentParty（HookServer 的 /party/ 路徑），
/// 再把結果寫回 stdout。不載入任何視窗，也不碰 AppKit。
///
/// 需要的環境變數（由 AgentParty 寫進 mcp-config）：
/// - `AGENTPARTY_ROLE_ID`：呼叫者是哪個角色
/// - `AGENTPARTY_HOOK_PORT`：AgentParty 的 localhost port
/// - `AGENTPARTY_PARTY_TOKEN`：每次啟動 App 隨機產生，避免其他程式冒用
enum MCPBridge {
    static let flag = "--mcp-bridge"

    static let instructions = """
    你在 AgentParty 裡，是隊伍中的一個角色。隊友是其他獨立的 AI agent（claude 或 codex），各自有自己的終端、工作資料夾和對話，看不到你的對話。
    - party_list：看有哪些隊友、他們在做什麼。
    - party_delegate：把一件完整的工作交給隊友。交辦會排隊送進隊友的終端，不會等結果，你可以先結束這一輪；
      隊友做完後，回報會以「【AgentParty 回報 …】」訊息出現在你的對話裡，再接著處理。
      交辦內容要寫清楚背景、相關檔案的完整路徑、要做什麼、期望的產出。
    - party_status：看你交出去的、和別人交給你的工作進度。
    收到「【AgentParty 交辦 …】」訊息，代表隊友把工作交給你：把它做完，最後一則回覆寫清楚結果（改了哪些檔案、結論是什麼），
    AgentParty 會自動轉交給對方。
    """

    static let tools: [[String: Any]] = [
        [
            "name": "party_list",
            "description": "列出 AgentParty 隊伍裡的隊友（名稱、使用的 CLI、目前狀態、工作資料夾、角色設定）。",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": readOnly,
        ],
        [
            "name": "party_delegate",
            "description": """
            把一件工作交給隊友（另一個 claude 或 codex 角色）。會立刻回傳，不會等結果；隊友完成後，回報會自動送進你的對話。
            隊友看不到你的對話，task 要包含完整的背景、檔案路徑、要做的事與期望的產出。
            """,
            "inputSchema": [
                "type": "object",
                "properties": [
                    "to": ["type": "string", "description": "隊友的名稱（用 party_list 查）"],
                    "task": ["type": "string", "description": "要交辦的工作內容"],
                ],
                "required": ["to", "task"],
            ],
            "annotations": [
                "title": "交辦給隊友",
                "readOnlyHint": false,
                "destructiveHint": false,
                "openWorldHint": false,
            ],
        ],
        [
            "name": "party_status",
            "description": "查看交辦的進度：你交給隊友的，以及隊友交給你的。",
            "inputSchema": ["type": "object", "properties": [String: Any]()],
            "annotations": readOnly,
        ],
    ]

    /// 只是查看、不會改任何東西的工具（CLI 可以據此不用每次詢問）
    private static let readOnly: [String: Any] = [
        "readOnlyHint": true,
        "destructiveHint": false,
        "idempotentHint": true,
        "openWorldHint": false,
    ]

    static func run() -> Never {
        let env = ProcessInfo.processInfo.environment
        let roleID = env["AGENTPARTY_ROLE_ID"] ?? ""
        let port = UInt16(env["AGENTPARTY_HOOK_PORT"] ?? "") ?? 0
        let token = env["AGENTPARTY_PARTY_TOKEN"] ?? ""

        while let line = readLine(strippingNewline: true) {
            guard !line.isEmpty,
                  let data = line.data(using: .utf8),
                  let message = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                  let method = message["method"] as? String else { continue }
            // 沒有 id 的是通知（例如 notifications/initialized），不用回
            guard let id = message["id"] else { continue }
            let params = message["params"] as? [String: Any] ?? [:]

            switch method {
            case "initialize":
                let version = params["protocolVersion"] as? String ?? "2025-06-18"
                reply(id: id, result: [
                    "protocolVersion": version,
                    "capabilities": ["tools": ["listChanged": false]],
                    "serverInfo": ["name": "agentparty", "version": "1.0"],
                    "instructions": instructions,
                ])
            case "ping":
                reply(id: id, result: [:])
            case "tools/list":
                reply(id: id, result: ["tools": tools])
            case "tools/call":
                let name = params["name"] as? String ?? ""
                let arguments = params["arguments"] as? [String: Any] ?? [:]
                let (text, isError) = call(tool: name, arguments: arguments, roleID: roleID, port: port, token: token)
                reply(id: id, result: [
                    "content": [["type": "text", "text": text]],
                    "isError": isError,
                ])
            default:
                write(["jsonrpc": "2.0", "id": id, "error": ["code": -32601, "message": "不支援的方法：\(method)"]])
            }
        }
        exit(0)
    }

    private static func reply(id: Any, result: [String: Any]) {
        write(["jsonrpc": "2.0", "id": id, "result": result])
    }

    private static func write(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object, options: [.withoutEscapingSlashes]) else { return }
        data.append(0x0A)
        FileHandle.standardOutput.write(data)
    }

    /// 轉給 AgentParty；連不上時回傳錯誤訊息給模型
    private static func call(tool: String, arguments: [String: Any], roleID: String, port: UInt16, token: String) -> (String, Bool) {
        guard port != 0, !roleID.isEmpty else {
            return ("交辦工具沒有設定好（缺少角色或 port），請在 AgentParty 重新啟動這個終端。", true)
        }
        let body = (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data("{}".utf8)
        guard let response = post(port: port, path: "/party/\(roleID)/\(tool)", token: token, body: body),
              let json = (try? JSONSerialization.jsonObject(with: response)) as? [String: Any],
              let text = json["text"] as? String else {
            return ("連不上 AgentParty（App 可能已經關閉或重新開啟過）。請在 AgentParty 重新啟動這個終端後再試。", true)
        }
        return (text, json["isError"] as? Bool ?? false)
    }

    /// 極簡的 HTTP POST（只連 127.0.0.1），回傳 body；失敗回傳 nil
    private static func post(port: UInt16, path: String, token: String, body: Data) -> Data? {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var timeout = timeval(tv_sec: 20, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let connected = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }

        var request = Data("""
        POST \(path) HTTP/1.1\r
        Host: 127.0.0.1\r
        Content-Type: application/json\r
        X-AgentParty-Token: \(token)\r
        Content-Length: \(body.count)\r
        Connection: close\r
        \r

        """.utf8)
        request.append(body)
        let sent = request.withUnsafeBytes { Darwin.send(fd, $0.baseAddress, request.count, 0) }
        guard sent == request.count else { return nil }

        var response = Data()
        var buffer = [UInt8](repeating: 0, count: 65536)
        while true {
            let n = recv(fd, &buffer, buffer.count, 0)
            if n <= 0 { break }
            response.append(buffer, count: n)
        }
        guard let headerEnd = response.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let status = String(data: response[..<headerEnd.lowerBound], encoding: .utf8) ?? ""
        // 狀態列像「HTTP/1.1 200 OK」：只看狀態碼，不管 HTTP 版本
        let statusLine = status.split(separator: "\r\n").first ?? ""
        guard statusLine.split(separator: " ").dropFirst().first == "200" else { return nil }
        return Data(response[headerEnd.upperBound...])
    }
}
