import Foundation

/// 在背景執行一個 CLI 指令並收集輸出（用和角色相同的 PATH 等環境變數）
enum CLIRunner {
    struct Output {
        let text: String
        let status: Int32
    }

    @MainActor
    static func environment(extra: [String: String] = [:]) -> [String: String] {
        var env: [String: String] = [:]
        for pair in SessionLauncher.baseEnvironment() {
            let parts = pair.split(separator: "=", maxSplits: 1).map(String.init)
            if parts.count == 2 { env[parts[0]] = parts[1] }
        }
        env["HOME"] = SessionLauncher.home
        env.merge(extra) { _, new in new }
        return env
    }

    static func run(_ exe: String, _ args: [String], environment: [String: String]) async -> Output {
        await Task.detached { () -> Output in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: exe)
            process.arguments = args
            process.environment = environment
            process.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return Output(text: "執行失敗：\(error.localizedDescription)", status: -1)
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Output(text: String(data: data, encoding: .utf8) ?? "", status: process.terminationStatus)
        }.value
    }
}

/// 用與角色相同的環境（含訂閱 token）執行 `claude auth status`，確認走的是訂閱登入。
enum ClaudeAuthCheck {
    struct Result {
        let summary: String
        let detail: String
        /// nil = 無法判斷（指令失敗或輸出看不懂）
        let loggedIn: Bool?
        /// claude auth status 的欄位（authMethod、subscriptionType、email…）
        let info: [String: String]
    }

    @MainActor
    static func run() async -> Result {
        var extra: [String: String] = [:]
        if ClaudeAuthMode.current == .token, let token = ClaudeToken.load() {
            extra["CLAUDE_CODE_OAUTH_TOKEN"] = token
        }
        let env = CLIRunner.environment(extra: extra)
        let exe = SessionLauncher.resolveExecutable(.claude) ?? "\(SessionLauncher.home)/.local/bin/claude"
        let output = await CLIRunner.run(exe, ["auth", "status"], environment: env)
        return summarize(redact(output.text))
    }

    /// 以防萬一，把看起來像 token 或 key 的字串遮掉
    private static func redact(_ s: String) -> String {
        s.replacingOccurrences(of: #"sk-ant-[A-Za-z0-9_\-]+"#, with: "sk-ant-…", options: .regularExpression)
    }

    private static func summarize(_ output: String) -> Result {
        guard let start = output.firstIndex(of: "{"),
              let data = String(output[start...]).data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return Result(summary: "無法解析", detail: output, loggedIn: nil, info: [:])
        }
        let loggedIn = json["loggedIn"] as? Bool ?? false
        var parts = [loggedIn ? "已登入" : "未登入"]
        for key in ["authMethod", "subscriptionType", "apiProvider"] {
            if let v = json[key] { parts.append("\(key): \(v)") }
        }
        let hidden: Set<String> = ["projectsDirectory", "configDirectory", "analyticsDisabled"]
        let detail = json.keys.sorted().filter { !hidden.contains($0) }
            .map { "\($0): \(json[$0] ?? "")" }
            .joined(separator: "\n")
        var info: [String: String] = [:]
        for (key, value) in json where !(value is NSNull) {
            info[key] = "\(value)"
        }
        return Result(summary: parts.joined(separator: " · "), detail: detail, loggedIn: loggedIn, info: info)
    }
}
