import SwiftUI

/// 程式進入點：`--mcp-bridge` 時只當交辦工具的 MCP 伺服器（不開視窗、不載入 App），
/// 其他情況照常啟動 AgentParty。
@main
enum Launcher {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains(MCPBridge.flag) {
            MCPBridge.run()
        }
        AgentPartyApp.main()
    }
}
