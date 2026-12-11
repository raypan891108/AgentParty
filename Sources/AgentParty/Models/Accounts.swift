import Foundation
import Observation

/// 設定畫面的 Claude 帳號狀態。
/// 角色啟動 claude 時注入 `CLAUDE_CODE_OAUTH_TOKEN`（訂閱 token），所以「帳號」就是那個 token 對應的訂閱。
@MainActor
@Observable
final class ClaudeAccount {
    private(set) var checking = false
    private(set) var loggedIn: Bool?
    private(set) var info: [String: String] = [:]
    private(set) var tokenText = "未設定"
    private(set) var hasToken = false

    func refresh() async {
        refreshToken()
        checking = true
        let result = await ClaudeAuthCheck.run()
        loggedIn = result.loggedIn
        info = result.info
        checking = false
    }

    /// 登出 claude 自己的登入（所有角色，以及你在終端裡用的 claude 都會被登出）
    func logout() async {
        let exe = SessionLauncher.resolveExecutable(.claude) ?? "\(SessionLauncher.home)/.local/bin/claude"
        _ = await CLIRunner.run(exe, ["auth", "logout"], environment: CLIRunner.environment())
        await refresh()
    }

    func refreshToken() {
        if let token = ClaudeToken.load() {
            hasToken = true
            tokenText = "sk-ant-…\(token.suffix(4))（來源：\(Self.sourceLabel(ClaudeToken.source))）"
        } else {
            hasToken = false
            tokenText = "未設定"
        }
    }

    /// 「已登入 · 訂閱 token · Max」這樣的一行
    var statusText: String {
        if checking && loggedIn == nil { return "檢查中…" }
        guard let loggedIn else { return "無法判斷（找不到 claude 或指令失敗）" }
        guard loggedIn else { return "未登入" }
        var parts = ["已登入"]
        switch info["authMethod"] {
        case "oauth_token": parts.append("訂閱 token")
        case "claude.ai": parts.append("Claude 帳號")
        case let method?: parts.append(method)
        case nil: break
        }
        if let plan = info["subscriptionType"], !plan.isEmpty { parts.append(plan.capitalized) }
        return parts.joined(separator: " · ")
    }

    /// claude auth status 有提供的話才顯示（用 token 登入時通常沒有）
    var email: String? { info["email"] ?? info["emailAddress"] }

    static func sourceLabel(_ source: String?) -> String {
        switch source {
        case "AgentParty": return "AgentParty 的鑰匙圈"
        case let other?: return other
        case nil: return "未知"
        }
    }
}

/// 設定畫面的 Codex 帳號狀態。codex 的登入存在 ~/.codex/auth.json，和 Codex App 共用。
@MainActor
@Observable
final class CodexAccount {
    private(set) var installed = true
    private(set) var checking = false
    private(set) var loggedIn: Bool?
    private(set) var method: String?
    private(set) var email: String?
    private(set) var name: String?
    private(set) var plan: String?

    static var authFile: URL {
        let home = ProcessInfo.processInfo.environment["CODEX_HOME"].map { URL(fileURLWithPath: $0) }
            ?? URL(fileURLWithPath: SessionLauncher.home).appendingPathComponent(".codex")
        return home.appendingPathComponent("auth.json")
    }

    func refresh() async {
        guard let exe = SessionLauncher.resolveExecutable(.codex) else {
            installed = false
            loggedIn = nil
            return
        }
        installed = true
        checking = true
        let output = await CLIRunner.run(exe, ["login", "status"], environment: CLIRunner.environment())
        let text = output.text
        if text.localizedCaseInsensitiveContains("Logged in") {
            loggedIn = true
            method = text.localizedCaseInsensitiveContains("ChatGPT") ? "ChatGPT 帳號"
                : text.localizedCaseInsensitiveContains("API key") ? "API key" : nil
        } else if text.localizedCaseInsensitiveContains("Not logged in") || output.status != 0 {
            loggedIn = false
            method = nil
        } else {
            loggedIn = nil
        }
        readIdentity()
        checking = false
    }

    /// 登出：刪掉 ~/.codex/auth.json（由 codex 自己處理）
    func logout() async {
        guard let exe = SessionLauncher.resolveExecutable(.codex) else { return }
        _ = await CLIRunner.run(exe, ["logout"], environment: CLIRunner.environment())
        await refresh()
    }

    var statusText: String {
        guard installed else { return "找不到 codex（可用 npm install -g @openai/codex 安裝）" }
        if checking && loggedIn == nil { return "檢查中…" }
        guard let loggedIn else { return "無法判斷" }
        guard loggedIn else { return "未登入" }
        return ["已登入", method, plan].compactMap { $0 }.joined(separator: " · ")
    }

    /// 從 auth.json 的 id_token 讀出 email、名字、方案（只在本機解碼，不送出任何東西）
    private func readIdentity() {
        email = nil
        name = nil
        plan = nil
        guard loggedIn == true,
              let data = try? Data(contentsOf: Self.authFile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tokens = json["tokens"] as? [String: Any],
              let idToken = tokens["id_token"] as? String else { return }
        let segments = idToken.split(separator: ".")
        guard segments.count >= 2 else { return }
        var payload = String(segments[1]).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        payload += String(repeating: "=", count: (4 - payload.count % 4) % 4)
        guard let decoded = Data(base64Encoded: payload),
              let claims = try? JSONSerialization.jsonObject(with: decoded) as? [String: Any] else { return }
        email = claims["email"] as? String
        name = claims["name"] as? String
        if let auth = claims["https://api.openai.com/auth"] as? [String: Any],
           let type = auth["chatgpt_plan_type"] as? String, !type.isEmpty {
            plan = type.capitalized
        }
    }
}
