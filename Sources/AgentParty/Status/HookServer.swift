import Darwin
import Foundation
import Network

/// 極簡 localhost HTTP server：接收 claude／codex hooks 用 curl 轉發過來的事件，以及交辦工具的呼叫。
/// 路徑格式：POST /hook/<roleID>/<事件名>，body 是 CLI 餵給 hook 的 JSON。
///
/// 安全：只綁 127.0.0.1，而且每個請求都要通過 `isTrusted`：
/// 不能有 Origin（擋網頁發出的跨站請求）、Host 必須是本機（擋 DNS rebinding）、要帶每次啟動隨機產生的通行碼。
final class HookServer: @unchecked Sendable {
    static let shared = HookServer()
    static let portRange: ClosedRange<UInt16> = 47824...47833

    /// 每次啟動 App 隨機產生；透過環境變數交給角色的 hooks 與交辦工具
    static let token = UUID().uuidString

    private let lock = NSLock()
    private var listener: NWListener?
    private var _port: UInt16?

    /// 第一次呼叫時啟動，回傳實際使用的 port；全部被占用則回傳 nil（退回用輸出判斷狀態）
    func startIfNeeded() -> UInt16? {
        lock.lock()
        defer { lock.unlock() }
        if let _port { return _port }
        for candidate in Self.portRange where Self.isPortFree(candidate) {
            do {
                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = .hostPort(
                    host: NWEndpoint.Host("127.0.0.1"),
                    port: NWEndpoint.Port(rawValue: candidate)!
                )
                let listener = try NWListener(using: params)
                listener.newConnectionHandler = { [weak self] connection in
                    connection.start(queue: .global(qos: .utility))
                    self?.receive(on: connection, buffer: Data())
                }
                listener.start(queue: .global(qos: .utility))
                self.listener = listener
                _port = candidate
                return candidate
            } catch {
                continue
            }
        }
        NSLog("AgentParty HookServer：\(Self.portRange) 都被占用，改用終端輸出判斷狀態")
        return nil
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self else {
                connection.cancel()
                return
            }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Self.parse(buffer) {
                guard Self.isTrusted(request) else {
                    Self.send(connection, status: "403 Forbidden", body: Data())
                    return
                }
                if request.path.hasPrefix("/party/") {
                    Self.handleParty(request, connection: connection)
                } else {
                    Self.respondAndClose(connection)
                    Self.dispatch(path: request.path, body: request.body)
                }
                return
            }
            if isComplete || error != nil || buffer.count > (1 << 20) {
                connection.cancel()
                return
            }
            self.receive(on: connection, buffer: buffer)
        }
    }

    /// 只接受本機程式（curl、交辦工具的橋接）帶著通行碼送來的請求
    private static func isTrusted(_ request: Request) -> Bool {
        // 瀏覽器發出的請求一定帶 Origin；curl 和橋接不會帶
        if request.headers["origin"] != nil { return false }
        // DNS rebinding 的請求，Host 會是攻擊者的網域
        let host = (request.headers["host"] ?? "").split(separator: ":").first.map(String.init) ?? ""
        guard host == "127.0.0.1" || host == "localhost" else { return false }
        return request.headers["x-agentparty-token"] == token
    }

    private static func dispatch(path: String, body: Data) {
        // /hook/<uuid>/<Event>
        let parts = path.split(separator: "/").map(String.init)
        guard parts.count == 3, parts[0] == "hook", let roleID = UUID(uuidString: parts[1]) else { return }
        let event = parts[2]
        Task { @MainActor in
            StatusCenter.shared.handle(roleID: roleID, event: event, body: body)
        }
    }

    /// 交辦工具：POST /party/<roleID>/<工具名稱>，body 是工具參數，回傳 {"text", "isError"}。
    /// 必須帶 X-AgentParty-Token（每次啟動 App 隨機產生），其他程式或網頁不能冒用。
    private static func handleParty(_ request: Request, connection: NWConnection) {
        let parts = request.path.split(separator: "/").map(String.init)
        guard parts.count == 3, let roleID = UUID(uuidString: parts[1]) else {
            send(connection, status: "404 Not Found", body: Data())
            return
        }
        let tool = parts[2]
        let token = request.headers["x-agentparty-token"] ?? ""
        let arguments = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
        let argumentsData = (try? JSONSerialization.data(withJSONObject: arguments)) ?? Data("{}".utf8)
        Task { @MainActor in
            guard token == PartyCenter.shared.token else {
                send(connection, status: "403 Forbidden", body: Data())
                return
            }
            let args = (try? JSONSerialization.jsonObject(with: argumentsData)) as? [String: Any] ?? [:]
            let result = PartyCenter.shared.handleTool(roleID: roleID, tool: tool, arguments: args)
            let body = (try? JSONSerialization.data(withJSONObject: ["text": result.text, "isError": result.isError])) ?? Data()
            send(connection, status: "200 OK", body: body)
        }
    }

    private nonisolated static func send(_ connection: NWConnection, status: String, body: Data) {
        var response = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
        response.append(body)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    struct Request {
        let path: String
        let headers: [String: String]
        let body: Data
    }

    /// headers 與 Content-Length 的 body 都到齊才回傳，否則 nil 繼續收
    private static func parse(_ buffer: Data) -> Request? {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headerText = String(data: buffer[..<headerEnd.lowerBound], encoding: .utf8) ?? ""
        let lines = headerText.components(separatedBy: "\r\n")
        let requestLine = lines.first?.split(separator: " ") ?? []
        let path = requestLine.count >= 2 ? String(requestLine[1]) : ""
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            let pair = line.split(separator: ":", maxSplits: 1)
            guard pair.count == 2 else { continue }
            headers[pair[0].lowercased().trimmingCharacters(in: .whitespaces)] = pair[1].trimmingCharacters(in: .whitespaces)
        }
        let contentLength = Int(headers["content-length"] ?? "") ?? 0
        let body = buffer[headerEnd.upperBound...]
        guard body.count >= contentLength else { return nil }
        return Request(path: path, headers: headers, body: Data(body.prefix(contentLength)))
    }

    private static func respondAndClose(_ connection: NWConnection) {
        let response = Data("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok".utf8)
        connection.send(content: response, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    private static func isPortFree(_ port: UInt16) -> Bool {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let result = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        return result == 0
    }
}

/// 只套用在 AgentParty 啟動的 claude 上的設定（透過 `claude --settings` 傳入，不改全域設定）：
/// - 狀態偵測用的 hooks（hooks server 有啟動時）
/// - 深色主題：AgentParty 是深色毛玻璃背景，所以改用 dark-daltonized
///   （和 Ray 全域的 light-daltonized 同樣是色盲友善版，只是換成深色）
enum SessionSettings {
    static let theme = "dark-daltonized"

    static func json(roleID: UUID, port: UInt16?) -> String {
        var settings: [String: Any] = ["theme": theme]
        if let port {
            settings["hooks"] = HookSettings.hooks(roleID: roleID, port: port)
            // 查看隊友與進度不會改任何東西，不用每次詢問；交辦（party_delegate）第一次仍會問你
            settings["permissions"] = ["allow": ["mcp__agentparty__party_list", "mcp__agentparty__party_status"]]
        }
        let data = (try? JSONSerialization.data(
            withJSONObject: settings,
            options: [.sortedKeys, .withoutEscapingSlashes]
        )) ?? Data("{}".utf8)
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

/// codex 的 hooks：用 `-c hooks.<事件>=[…]` 在啟動時帶入（session-flags 設定層，會和
/// 全域 config.toml 的 hooks 合併，不會蓋掉使用者原本的 notify 或 hooks）。
///
/// 所有角色共用同一串指令，角色 ID 和 port 透過環境變數傳入，
/// 所以 codex 的「信任 hooks」只需要按一次。事件名稱由 payload 的 hook_event_name 判斷。
enum CodexHooks {
    static let events = [
        "SessionStart", "SessionEnd", "UserPromptSubmit",
        "PreToolUse", "PostToolUse", "PermissionRequest",
        "Stop", "Interrupt",
    ]

    /// 用 $VAR（不加大括號），由 shell 展開；codex 自己只會替換 ${…} 形式的變數
    static let command =
        "curl -s -m 2 -X POST -H \"X-AgentParty-Token: $AGENTPARTY_HOOK_TOKEN\" --data-binary @- http://127.0.0.1:$AGENTPARTY_HOOK_PORT/hook/$AGENTPARTY_ROLE_ID/codex >/dev/null 2>&1 || true"

    static func configArgs() -> [String] {
        events.flatMap { event in
            ["-c", "hooks.\(event)=[{hooks=[{type=\"command\",command='\(command)'}]}]"]
        }
    }
}

enum HookSettings {
    static let events = [
        "SessionStart", "UserPromptSubmit",
        "PreToolUse", "PostToolUse", "PostToolUseFailure",
        "PermissionRequest", "Notification",
        "Stop", "StopFailure", "SessionEnd",
    ]
    private static let toolEvents: Set<String> = ["PreToolUse", "PostToolUse", "PostToolUseFailure", "PermissionRequest"]

    static func hooks(roleID: UUID, port: UInt16) -> [String: Any] {
        var hooks: [String: Any] = [:]
        for event in events {
            let url = "http://127.0.0.1:\(port)/hook/\(roleID.uuidString)/\(event)"
            // 通行碼從環境變數讀（角色啟動時帶入），不寫死在設定裡
            let command = "curl -s -m 2 -X POST -H \"X-AgentParty-Token: $AGENTPARTY_HOOK_TOKEN\" --data-binary @- \(url) >/dev/null 2>&1 || true"
            var entry: [String: Any] = ["hooks": [["type": "command", "command": command, "timeout": 5]]]
            if toolEvents.contains(event) { entry["matcher"] = "*" }
            hooks[event] = [entry]
        }
        return hooks
    }
}
