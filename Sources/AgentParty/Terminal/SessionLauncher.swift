import Foundation
import SwiftTerm

struct LaunchCommand {
    /// 交給 `/bin/zsh -l -c` 執行的指令（已用單引號跳脫）
    let shellCommand: String
    /// 顯示在終端第一行、給人看的版本（長參數會縮短）
    let display: String
    let environment: [String]
    let executableFound: Bool
    /// claude 角色：注入的訂閱 token 來源（nil = 沒找到 token）
    let tokenSource: String?
}

/// 把角色設定轉成真正的 claude / codex 指令。App 只是終端外殼，不呼叫任何 API。
@MainActor
enum SessionLauncher {
    static let home = FileManager.default.homeDirectoryForCurrentUser.path

    static func candidates(for agent: AgentKind) -> [String] {
        let name = agent.rawValue
        var list = [
            "\(home)/.local/bin/\(name)",
            "/opt/homebrew/bin/\(name)",
            "/usr/local/bin/\(name)",
        ]
        switch agent {
        case .claude:
            list.append("\(home)/.claude/local/claude")
        case .codex:
            list += ["\(home)/.npm-global/bin/codex", "\(home)/.bun/bin/codex"]
        }
        return list
    }

    static func resolveExecutable(_ agent: AgentKind) -> String? {
        candidates(for: agent).first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    /// Claude Code 把對話存在 ~/.claude/projects/<編碼後的路徑>/<uuid>.jsonl。
    /// 路徑編碼遇到中文等字元規則不明，所以直接掃描所有專案資料夾。
    static func claudeSessionExists(_ id: UUID) -> Bool {
        let projects = URL(fileURLWithPath: home).appendingPathComponent(".claude/projects", isDirectory: true)
        guard let dirs = try? FileManager.default.contentsOfDirectory(atPath: projects.path) else { return false }
        let file = "\(id.uuidString.lowercased()).jsonl"
        return dirs.contains {
            FileManager.default.fileExists(atPath: projects.appendingPathComponent($0).appendingPathComponent(file).path)
        }
    }

    static func arguments(for role: Role) -> [String] {
        var args: [String] = []
        let prompt = role.prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = role.model?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        switch role.agent {
        case .claude:
            let sid = role.sessionId.uuidString.lowercased()
            if claudeSessionExists(role.sessionId) {
                args += ["--resume", sid]
            } else {
                args += ["--session-id", sid, "-n", role.name]
            }
            // resume 時也重新帶入，避免角色設定消失
            if !prompt.isEmpty { args += ["--append-system-prompt", prompt] }
            if !model.isEmpty { args += ["--model", model] }
            if let mode = role.permissionMode, !mode.isEmpty { args += ["--permission-mode", mode] }
            // 狀態偵測用的 hooks 與深色主題，只影響這個 session
            let port = HookServer.shared.startIfNeeded()
            // 交辦工具（MCP），會和你原本的 MCP 伺服器合併
            if let port, PartyCenter.enabled, let config = PartyMCPConfig.json(roleID: role.id, port: port) {
                args += ["--mcp-config", config]
            }
            args += ["--settings", SessionSettings.json(roleID: role.id, port: port)]

        case .codex:
            // 有記下 session id 就接續原本的對話；第一次啟動才送出角色設定
            let resuming = role.codexSessionId != nil
            if let sid = role.codexSessionId { args += ["resume", sid] }
            // 不在 AgentParty 裡跳「有新版」畫面：它預設選「Update now」，一個 Enter（包括交辦送進來的）
            // 就會跑 npm install -g，而 codex 若是用 sudo 裝的，更新會因權限失敗、codex 跟著結束。
            args += ["-c", "check_for_update_on_startup=false"]
            if let port = HookServer.shared.startIfNeeded() {
                args += CodexHooks.configArgs()
                // 交辦工具（MCP），用 -c 帶入，會和 config.toml 裡原本的 MCP 伺服器合併
                if PartyCenter.enabled { args += PartyMCPConfig.codexArgs(roleID: role.id, port: port) }
            }
            // 開發測試專用：略過 hooks 信任（只對這次啟動有效，不寫入設定）。正式使用時不設定
            if ProcessInfo.processInfo.environment["AGENTPARTY_CODEX_BYPASS_HOOK_TRUST"] == "1" {
                args.append("--dangerously-bypass-hook-trust")
            }
            if !model.isEmpty { args += ["--model", model] }
            if !resuming && !prompt.isEmpty { args.append(prompt) }
        }
        return args
    }

    static func command(for role: Role) -> LaunchCommand {
        let exe = resolveExecutable(role.agent)
        let args = arguments(for: role)
        let shell = "exec " + ([exe ?? role.agent.rawValue] + args).map(shellQuote).joined(separator: " ")
        let display = ([role.agent.rawValue] + displayArgs(args)).joined(separator: " ")
        var env = environment(for: role)
        var tokenSource: String?
        // 只有選了「訂閱 token」才注入；預設用 claude 自己的登入
        if role.agent == .claude, ClaudeAuthMode.current == .token, let token = ClaudeToken.load() {
            env.append("CLAUDE_CODE_OAUTH_TOKEN=\(token)")
            tokenSource = ClaudeToken.source
        }
        return LaunchCommand(
            shellCommand: shell,
            display: display,
            environment: env,
            executableFound: exe != nil,
            tokenSource: tokenSource
        )
    }

    /// 從 Finder 打開的 .app 不會繼承 shell 的 PATH，所以這裡自己補上常見路徑；
    /// 再透過 `zsh -l` 載入 .zprofile（Homebrew）。
    static func environment(for role: Role) -> [String] {
        var env = baseEnvironment() + ["AGENTPARTY_ROLE_ID=\(role.id.uuidString)"]
        if let port = HookServer.shared.startIfNeeded() {
            env.append("AGENTPARTY_HOOK_PORT=\(port)")
            env.append("AGENTPARTY_HOOK_TOKEN=\(HookServer.token)")
        }
        return env
    }

    /// 給人看的參數：codex 的一長串 `-c hooks.…` 收成一個 `<AgentParty hooks>`
    private static func displayArgs(_ args: [String]) -> [String] {
        var out: [String] = []
        var addedHooks = false
        var addedParty = false
        var i = 0
        while i < args.count {
            if args[i] == "-c", i + 1 < args.count, args[i + 1].hasPrefix("hooks.") {
                if !addedHooks { out += ["-c", "<AgentParty hooks>"]; addedHooks = true }
                i += 2
                continue
            }
            if args[i] == "-c", i + 1 < args.count, args[i + 1].hasPrefix("mcp_servers.\(PartyMCPConfig.serverName).") {
                if !addedParty { out += ["-c", "<AgentParty 交辦工具>"]; addedParty = true }
                i += 2
                continue
            }
            out.append(displayArg(args[i]))
            i += 1
        }
        return out
    }

    static func baseEnvironment() -> [String] {
        var env = Terminal.getEnvironmentVariables(termName: "xterm-256color", trueColor: true)
        let inherited = ProcessInfo.processInfo.environment
        for key in ["TMPDIR", "SSH_AUTH_SOCK", "LC_ALL", "LC_CTYPE"] {
            if let value = inherited[key] { env.append("\(key)=\(value)") }
        }
        env.append("SHELL=/bin/zsh")
        // 不讓每個 claude 各自在背景下載新版（每次約 340 MB、彼此不共用，角色一多就把網路吃滿）。
        // 需要新版時到「設定 → 進階 → 更新」下載一次。
        env.append("DISABLE_AUTOUPDATER=1")
        env.append("PATH=\(home)/.local/bin:/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin")
        return env
    }

    static func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private static func displayArg(_ s: String) -> String {
        if s.hasPrefix("{\"hooks\"") || s.hasPrefix("{\"theme\"") || s.hasPrefix("{\"permissions\"") { return "<AgentParty 設定>" }
        if s.hasPrefix("{\"mcpServers\"") { return "<AgentParty 交辦工具>" }
        let flat = s.replacingOccurrences(of: "\n", with: " ")
        let short = flat.count > 36 ? String(flat.prefix(34)) + "…" : flat
        return short.contains(" ") ? "\"\(short)\"" : short
    }
}

/// 交辦工具的 MCP 設定：用 AgentParty 自己的執行檔加上 `--mcp-bridge` 當 MCP 伺服器
@MainActor
enum PartyMCPConfig {
    static let serverName = "agentparty"

    private static func env(roleID: UUID, port: UInt16) -> [String: String] {
        [
            "AGENTPARTY_ROLE_ID": roleID.uuidString,
            "AGENTPARTY_HOOK_PORT": String(port),
            "AGENTPARTY_PARTY_TOKEN": PartyCenter.shared.token,
        ]
    }

    /// claude：`--mcp-config '<JSON>'`
    static func json(roleID: UUID, port: UInt16) -> String? {
        guard let exe = Bundle.main.executableURL?.path else { return nil }
        let config: [String: Any] = [
            "mcpServers": [
                serverName: [
                    "type": "stdio",
                    "command": exe,
                    "args": [MCPBridge.flag],
                    "env": env(roleID: roleID, port: port),
                ],
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: config, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    /// codex：`-c mcp_servers.agentparty.<欄位>=<TOML 值>`
    static func codexArgs(roleID: UUID, port: UInt16) -> [String] {
        guard let exe = Bundle.main.executableURL?.path else { return [] }
        let prefix = "mcp_servers.\(serverName)"
        let envTable = env(roleID: roleID, port: port)
            .sorted { $0.key < $1.key }
            .map { "\($0.key)=\(toml($0.value))" }
            .joined(separator: ",")
        return [
            "-c", "\(prefix).command=\(toml(exe))",
            "-c", "\(prefix).args=[\(toml(MCPBridge.flag))]",
            "-c", "\(prefix).env={\(envTable)}",
        ]
    }

    /// TOML 的基本字串（加引號、跳脫反斜線與引號）
    private static func toml(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}
