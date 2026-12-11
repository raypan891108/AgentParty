import AppKit
import Foundation

/// 把 claude hooks 事件轉成角色狀態，並在需要時發系統通知。
///
/// | 事件 | 狀態 |
/// |---|---|
/// | SessionStart / SessionEnd | 待命 |
/// | UserPromptSubmit / PreToolUse / PostToolUse(Failure) | 工作中 |
/// | PermissionRequest / Notification（權限、提問） | 等你回覆 |
/// | Stop | 完成（XP +1） |
/// | StopFailure | 待命（這一輪出錯） |
@MainActor
final class StatusCenter {
    static let shared = StatusCenter()

    /// 正在看的角色完成後，「完成」狀態保留多久再回到待命
    private let doneLinger: TimeInterval = 2.5

    func handle(roleID: UUID, event: String, body: Data) {
        let store = RoleStore.shared
        guard let role = store.role(roleID),
              let session = TerminalRegistry.shared.existing(roleID),
              session.started, !session.exited else { return }
        session.hooksActive = true

        let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        // codex 的 hooks 共用同一個網址，事件名稱放在 payload 裡
        let event = event == "codex" ? Self.normalize(json["hook_event_name"] as? String ?? "") : event
        logIfDebugging(role: role, event: event, json: json)
        let tool = (json["tool_name"] as? String).map(Self.toolLabel)

        // 記下 codex 的 session id，重開時用 `codex resume <id>` 接續
        if role.agent == .codex, let sid = json["session_id"] as? String, !sid.isEmpty, role.codexSessionId != sid {
            var updated = role
            updated.codexSessionId = sid
            store.update(updated)
        }

        switch event {
        case "SessionStart", "SessionEnd":
            store.setRuntime(roleID, .running(.idle))

        case "UserPromptSubmit":
            store.setRuntime(roleID, .running(.working), detail: "思考中")
            PartyCenter.shared.promptSubmitted(roleID)

        case "PreToolUse", "PostToolUse", "PostToolUseFailure":
            store.setRuntime(roleID, .running(.working), detail: tool)

        case "PermissionRequest":
            setWaiting(role, detail: "需要你允許使用 \(tool ?? "工具")")

        case "Notification":
            let type = json["notification_type"] as? String ?? ""
            let message = json["message"] as? String ?? ""
            // 閒置提醒（「Claude is waiting for your input」）和登入成功不算需要回覆
            if type == "idle_prompt" || type == "auth_success"
                || message.localizedCaseInsensitiveContains("waiting for your input") {
                return
            }
            // 權限詢問已經由 PermissionRequest 處理，這裡只補上沒有收到的情況
            if store.state(roleID) == .running(.waiting) { return }
            setWaiting(role, detail: message.isEmpty ? "需要你回覆" : message)

        case "Stop":
            setDone(role, json: json)
            PartyCenter.shared.turnEnded(roleID, lastMessage: json["last_assistant_message"] as? String, failed: false)

        case "StopFailure":
            store.setRuntime(roleID, .running(.idle), detail: "這一輪出錯了")
            PartyCenter.shared.turnEnded(roleID, lastMessage: nil, failed: true)

        case "Interrupt":
            store.setRuntime(roleID, .running(.idle), detail: "已中斷")
            PartyCenter.shared.turnEnded(roleID, lastMessage: "（被中斷了）", failed: true)

        default:
            break
        }
    }

    /// 使用者看到這個角色了：清掉「完成」狀態與它的通知
    func acknowledge(_ id: UUID) {
        Notifier.shared.remove(roleID: id)
        guard RoleStore.shared.state(id) == .running(.done) else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            if RoleStore.shared.state(id) == .running(.done) {
                RoleStore.shared.setRuntime(id, .running(.idle))
            }
        }
    }

    func acknowledgeSelected() {
        if let id = RoleStore.shared.selectedID { acknowledge(id) }
    }

    // MARK: -

    private func isViewing(_ id: UUID) -> Bool {
        NSApp.isActive && RoleStore.shared.selectedID == id
    }

    private func setWaiting(_ role: Role, detail: String) {
        RoleStore.shared.setRuntime(role.id, .running(.waiting), detail: detail)
        if !isViewing(role.id) {
            Notifier.shared.post(title: "\(role.name) 在等你", body: detail, roleID: role.id)
        }
    }

    private func setDone(_ role: Role, json: [String: Any]) {
        let store = RoleStore.shared
        let evolvedTo = store.addXP(role.id)
        store.setRuntime(role.id, .running(.done))

        if let stage = evolvedTo {
            announceEvolution(role, stage: stage)
        }

        if isViewing(role.id) {
            DispatchQueue.main.asyncAfter(deadline: .now() + doneLinger) {
                if store.state(role.id) == .running(.done) {
                    store.setRuntime(role.id, .running(.idle))
                }
            }
        } else {
            let xp = store.role(role.id)?.xp ?? 0
            var body = "這一輪做完了（第 \(xp) 次完成）"
            if let last = json["last_assistant_message"] as? String, !last.isEmpty {
                body = String(last.replacingOccurrences(of: "\n", with: " ").prefix(120))
            }
            if evolvedTo == nil {
                Notifier.shared.post(title: "\(role.name) 完成了", body: body, roleID: role.id)
            }
        }
    }

    /// 進化通知（取代同一輪的「完成」通知）
    func announceEvolution(_ role: Role, stage: Int) {
        let xp = RoleStore.shared.role(role.id)?.xp ?? 0
        Notifier.shared.post(
            title: "\(role.name) 進化了！",
            body: "進化成「\(Evolution.name(stage: stage))」型態（已完成 \(xp) 次）",
            roleID: role.id
        )
    }

    /// pre_tool_use → PreToolUse（以防 codex 送來 snake_case 的事件名稱）
    private static func normalize(_ name: String) -> String {
        guard name.contains("_") else { return name }
        return name.split(separator: "_").map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined()
    }

    private static func toolLabel(_ name: String) -> String {
        // MCP 工具名稱很長（mcp__server__tool），只留最後一段
        if name.hasPrefix("mcp__"), let last = name.split(separator: "_").last {
            return String(last)
        }
        return name
    }

    private func logIfDebugging(role: Role, event: String, json: [String: Any]) {
        guard let dir = TerminalRegistry.dumpDirectory else { return }
        var fields: [String] = []
        for key in ["tool_name", "notification_type", "message", "last_assistant_message"] {
            if let v = json[key] { fields.append("\(key)=\(String(describing: v).prefix(80))") }
        }
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(role.name) \(event) keys=\(json.keys.sorted()) \(fields.joined(separator: " "))\n"
        let path = "\(dir)/hooks.log"
        if let handle = FileHandle(forWritingAtPath: path) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
