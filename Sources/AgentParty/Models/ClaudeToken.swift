import Foundation
import Security

/// Claude 訂閱登入 token（`claude setup-token` 產生，走訂閱額度，不是 API key）。
///
/// 只在「登入方式」選「訂閱 token」時使用：啟動 claude 時用 `CLAUDE_CODE_OAUTH_TOKEN` 注入。
/// 預設的登入方式是 claude 自己的登入，不需要這個。
///
/// 讀取順序：App 的環境變數 → 鑰匙圈裡 AgentParty 自己存的項目。
@MainActor
enum ClaudeToken {
    private static let account = "oauth-token"
    private static let ownService = "AgentParty"
    private static var cached: String?
    private(set) static var source: String?

    static func load() -> String? {
        if let cached { return cached }
        if let env = ProcessInfo.processInfo.environment["CLAUDE_CODE_OAUTH_TOKEN"], !env.isEmpty {
            cached = env
            source = "環境變數"
            return env
        }
        if let token = read(service: ownService), !token.isEmpty {
            cached = token
            source = ownService
            return token
        }
        return nil
    }

    @discardableResult
    static func save(_ token: String) -> Bool {
        delete()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ownService,
            kSecAttrAccount as String: account,
            kSecValueData as String: Data(token.utf8),
        ]
        let ok = SecItemAdd(query as CFDictionary, nil) == errSecSuccess
        if ok {
            cached = token
            source = ownService
        }
        return ok
    }

    /// 刪除 AgentParty 存在鑰匙圈的 token
    static func clearOwn() {
        delete()
        cached = nil
        source = nil
    }

    private static func delete() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: ownService,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(query as CFDictionary)
    }

    private static func read(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// claude 角色怎麼登入（設定 → 帳號 → Claude → 登入方式）
enum ClaudeAuthMode: String, CaseIterable, Identifiable {
    /// 用 claude 自己的登入（`/login`、`claude auth login`）：存在鑰匙圈、會自動更新，所有角色共用
    case cliLogin
    /// AgentParty 用 `CLAUDE_CODE_OAUTH_TOKEN` 注入訂閱 token。優先順序比 claude 自己的登入高，
    /// token 被撤銷時每個角色都會壞，在角色裡 /login 也救不回來
    case token

    static let key = "claudeAuthMode"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .cliLogin: return "claude 自己的登入（建議）"
        case .token: return "訂閱 token"
        }
    }

    /// 預設用 claude 自己的登入
    @MainActor
    static var current: ClaudeAuthMode {
        UserDefaults.standard.string(forKey: key).flatMap(ClaudeAuthMode.init(rawValue:)) ?? .cliLogin
    }
}
