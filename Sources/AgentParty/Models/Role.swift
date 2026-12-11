import Foundation

/// 角色使用的 CLI。App 只負責在終端裡執行它，不碰任何 API。
enum AgentKind: String, Codable, CaseIterable, Identifiable {
    case claude, codex
    var id: String { rawValue }
}

/// 怪獸屬性（決定配色）。順序與 SpriteGenerator 的建議屬性對應，勿任意調換。
enum Element: String, Codable, CaseIterable, Identifiable {
    case fire, grass, water, electric, psychic, ghost, dark
    var id: String { rawValue }

    var label: String {
        switch self {
        case .fire: return "火"
        case .grass: return "草"
        case .water: return "水"
        case .electric: return "電"
        case .psychic: return "超能"
        case .ghost: return "幽靈"
        case .dark: return "暗"
        }
    }
}

/// 怪獸的風格：可愛（圓滾滾的小生物）或帥氣（修長、眼神銳利，有鬃毛／角／尾巴）
enum SpriteStyle: String, Codable, CaseIterable, Identifiable {
    case cute, cool
    var id: String { rawValue }

    var label: String {
        switch self {
        case .cute: return "可愛"
        case .cool: return "帥氣"
        }
    }
}

struct SpriteSpec: Codable, Equatable {
    var seed: UInt32
    var element: Element
    var style: SpriteStyle = .cute
}

extension SpriteSpec {
    /// 舊版的 roles.json 沒有 style 欄位：讀進來當成可愛風格，外型維持原樣
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        seed = try c.decode(UInt32.self, forKey: .seed)
        element = try c.decode(Element.self, forKey: .element)
        style = try c.decodeIfPresent(SpriteStyle.self, forKey: .style) ?? .cute
    }
}

struct Role: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var agent: AgentKind
    var workdir: String
    var prompt: String = ""
    var model: String?
    var permissionMode: String?
    /// claude 用 `--session-id` 建立、之後用 `--resume` 接續
    var sessionId = UUID()
    /// codex 的 session id（由 SessionStart hook 回報），之後用 `codex resume <id>` 接續
    var codexSessionId: String?
    var sprite: SpriteSpec
    /// 完成次數，決定進化型態（見 Evolution）
    var xp = 0
    var createdAt = Date()

    var stage: Int { Evolution.stage(xp: xp) }
}

/// CLI 執行中時在做什麼（claude 由 hooks 回報；codex 暫時用終端輸出判斷）
enum Activity: Equatable {
    case idle      // 待命：等你下指令
    case working   // 工作中
    case waiting   // 等你回覆：權限詢問等
    case done      // 完成：這一輪做完了，你還沒看

    var label: String {
        switch self {
        case .idle: return "待命"
        case .working: return "工作中"
        case .waiting: return "等你回覆"
        case .done: return "完成"
        }
    }
}

/// 終端的執行狀態（只存在記憶體，不寫入檔案）
enum RuntimeState: Equatable {
    case notStarted
    case running(Activity)
    case exited(code: Int32?)

    var label: String {
        switch self {
        case .notStarted: return "未啟動"
        case .running(let activity): return activity.label
        case .exited: return "已結束"
        }
    }

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    /// 需要你注意：等你回覆，或做完了還沒看
    var needsAttention: Bool {
        self == .running(.waiting) || self == .running(.done)
    }
}

/// Claude Code 的權限模式（依本機 claude 2.1.310 的 --help）
enum PermissionModeOption {
    static let all: [(value: String, label: String)] = [
        ("", "預設"),
        ("acceptEdits", "acceptEdits（自動接受檔案修改）"),
        ("plan", "plan（只規劃，不修改）"),
        ("auto", "auto"),
        ("manual", "manual"),
        ("dontAsk", "dontAsk"),
        ("bypassPermissions", "bypassPermissions（略過所有權限，危險）"),
    ]
}
