import AppKit
import Foundation
import Observation

/// 一件交辦：一個角色（claude 或 codex）把工作交給另一個角色
struct Delegation: Identifiable, Equatable {
    enum Status: Equatable {
        /// 排隊中：等對方待命
        case queued
        /// 已打進對方的終端，等它開始
        case delivered
        /// 對方正在處理
        case working
        /// 對方做完了，回報排隊送回交辦人
        case reporting
        /// 回報已送達交辦人
        case finished
    }

    let id: Int
    let from: UUID
    let to: UUID
    let task: String
    /// 交辦人正在處理的那件交辦（巢狀交辦用）；交辦人自己發起的為 nil
    let parent: Int?
    /// 第幾層交辦（自己發起的是 1）
    let depth: Int
    var status: Status = .queued
    var deliveredAt: Date?
    var resentEnter = false
    /// 對方最後一則回覆（或沒完成的原因）
    var report: String?
    /// 沒有正常完成（出錯、終端結束）
    var failed = false
}

/// 交辦中心：處理交辦工具的呼叫，把任務送進對方的終端，等它做完再把結果送回交辦人。
///
/// 送進終端的時機：對方是待命或完成狀態、終端已安靜 1 秒、你 4 秒內沒在那個終端打字。
/// 交辦只存在記憶體裡，關掉 App 就清空。
@MainActor
@Observable
final class PartyCenter {
    static let shared = PartyCenter()

    /// 每次啟動 App 隨機產生，只有帶著它的請求才能使用交辦工具
    var token: String { HookServer.token }

    /// 設定 → 進階的「讓 claude 角色互相交辦工作」（預設開啟）
    static let enabledKey = "partyEnabled"
    static var enabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    /// 交辦鏈最多幾層（A→B→C 是兩層）
    static let maxDepth = 3
    /// 每個角色最多同時有幾件交辦在排隊
    static let maxQueued = 3
    /// 回報超過這個長度就另存成檔案，只送摘要
    static let inlineReportLimit = 6000

    private(set) var delegations: [Delegation] = []
    @ObservationIgnored private var nextID = 1
    @ObservationIgnored private var timer: Timer?
    /// 最近一次送東西進某個終端的時間（避免在對方開始處理前又送一次）
    @ObservationIgnored private var lastDelivery: [UUID: Date] = [:]
    /// 從什麼時候開始等某個終端安靜下來（等太久就不管終端輸出）
    @ObservationIgnored private var waitingSince: [UUID: Date] = [:]

    // MARK: - 工具呼叫（由 HookServer 轉進來）

    func handleTool(roleID: UUID, tool: String, arguments: [String: Any]) -> (text: String, isError: Bool) {
        let store = RoleStore.shared
        guard let caller = store.role(roleID) else {
            return ("找不到呼叫者的角色（可能已經被刪除）。", true)
        }
        guard Self.enabled else {
            return ("交辦功能已在 AgentParty 的設定中關閉，請自己完成這件工作。", true)
        }
        switch tool {
        case "party_list":
            return (listText(for: caller), false)
        case "party_delegate":
            let to = (arguments["to"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let task = (arguments["task"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            return delegate(from: caller, to: to, task: task)
        case "party_status":
            return (statusText(for: caller), false)
        default:
            return ("不支援的工具：\(tool)", true)
        }
    }

    private func listText(for caller: Role) -> String {
        let store = RoleStore.shared
        var lines = ["你是「\(caller.name)」。隊友："]
        let others = store.roles.filter { $0.id != caller.id }
        if others.isEmpty { return "你是「\(caller.name)」。目前隊伍裡沒有其他隊友。" }
        for role in others {
            var parts = [role.name, role.agent.rawValue, store.state(role.id).label]
            parts.append("資料夾：\(Self.abbreviate(role.workdir))")
            let prompt = role.prompt.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
            if !prompt.isEmpty { parts.append("角色設定：\(prompt.prefix(80))") }
            lines.append("- " + parts.joined(separator: "｜"))
        }
        return lines.joined(separator: "\n")
    }

    private func delegate(from caller: Role, to name: String, task: String) -> (text: String, isError: Bool) {
        let store = RoleStore.shared
        guard !task.isEmpty else { return ("task 是空的，請寫清楚要交辦的工作。", true) }
        guard let target = findRole(named: name) else {
            let names = store.roles.filter { $0.id != caller.id }.map { "「\($0.name)」" }.joined(separator: "、")
            return ("找不到叫「\(name)」的隊友。目前的隊友：\(names.isEmpty ? "（沒有）" : names)", true)
        }
        guard target.id != caller.id else { return ("不能交辦給自己。", true) }
        // 呼叫者正在處理別人交辦的工作 → 這是巢狀交辦
        let parent = delegations.last { $0.to == caller.id && ($0.status == .working || $0.status == .delivered) }
        let depth = (parent?.depth ?? 0) + 1
        guard depth <= Self.maxDepth else {
            return ("交辦鏈已經 \(Self.maxDepth) 層了，不能再往下交辦。請自己完成，或把目前的進度回報給交辦你的人。", true)
        }
        let queued = delegations.filter { $0.to == target.id && [.queued, .delivered, .working].contains($0.status) }
        guard queued.count < Self.maxQueued else {
            return ("「\(target.name)」手上已經有 \(queued.count) 件交辦，請晚點再交辦，或交給其他隊友。", true)
        }

        let item = Delegation(id: nextID, from: caller.id, to: target.id, task: task, parent: parent?.id, depth: depth)
        nextID += 1
        delegations.append(item)
        startTimer()
        tick()

        let position = queued.count + 1
        let wait = position == 1 ? "對方待命時就會開始" : "目前排在第 \(position) 位"
        return ("""
        已交給「\(target.name)」（交辦 #\(item.id)），\(wait)。
        不用等待，可以先結束這一輪；對方做完後，回報會以「【AgentParty 回報 #\(item.id)】」出現在你的對話裡。
        """, false)
    }

    private func statusText(for caller: Role) -> String {
        let mine = delegations.filter { $0.from == caller.id || $0.to == caller.id }
        guard !mine.isEmpty else { return "目前沒有交辦。" }
        let store = RoleStore.shared
        return mine.map { d in
            let other = store.role(d.from == caller.id ? d.to : d.from)?.name ?? "（已刪除的角色）"
            let direction = d.from == caller.id ? "你 → 「\(other)」" : "「\(other)」 → 你"
            return "#\(d.id) \(direction)：\(Self.label(d))｜\(d.task.replacingOccurrences(of: "\n", with: " ").prefix(60))"
        }.joined(separator: "\n")
    }

    private func findRole(named raw: String) -> Role? {
        let roles = RoleStore.shared.roles
        let name = raw.trimmingCharacters(in: CharacterSet(charactersIn: " 「」\"'"))
        if let exact = roles.first(where: { $0.name == name }) { return exact }
        if let loose = roles.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { return loose }
        let partial = roles.filter { $0.name.localizedCaseInsensitiveContains(name) }
        return partial.count == 1 ? partial[0] : nil
    }

    // MARK: - 終端事件（由 StatusCenter、TerminalSession 通知）

    /// 對方送出了一則訊息：送進去的交辦開始處理了
    func promptSubmitted(_ roleID: UUID) {
        for i in delegations.indices where delegations[i].to == roleID && delegations[i].status == .delivered {
            delegations[i].status = .working
        }
    }

    /// 對方這一輪結束：交辦完成（除非它還在等自己交出去的工作）
    func turnEnded(_ roleID: UUID, lastMessage: String?, failed: Bool) {
        for i in delegations.indices where delegations[i].to == roleID
            && (delegations[i].status == .working || delegations[i].status == .delivered) {
            let id = delegations[i].id
            let waitingOnChildren = delegations.contains {
                $0.parent == id && [.queued, .delivered, .working, .reporting].contains($0.status)
            }
            if waitingOnChildren { continue }
            delegations[i].status = .reporting
            delegations[i].failed = failed
            let text = lastMessage?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            delegations[i].report = failed
                ? "（這一輪出錯了，沒有完成）" + (text.isEmpty ? "" : "\n\(text)")
                : (text.isEmpty ? "（對方做完了，但沒有留下回覆）" : text)
        }
        startTimer()
    }

    /// 終端結束：還在處理的交辦算失敗，回報給交辦人
    func terminalExited(_ roleID: UUID) {
        let name = RoleStore.shared.role(roleID)?.name ?? "對方"
        for i in delegations.indices where delegations[i].to == roleID
            && (delegations[i].status == .working || delegations[i].status == .delivered) {
            delegations[i].status = .reporting
            delegations[i].failed = true
            delegations[i].report = "（「\(name)」的終端結束了，這件交辦沒有完成）"
        }
        startTimer()
    }

    // MARK: - 送進終端

    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { _ in
            MainActor.assumeIsolated { PartyCenter.shared.tick() }
        }
    }

    private func tick() {
        let pending = delegations.filter { [.queued, .delivered, .reporting].contains($0.status) }
        if pending.isEmpty && !delegations.contains(where: { $0.status == .working }) {
            timer?.invalidate()
            timer = nil
            return
        }

        // 送進去了卻一直沒開始：補按一次 Enter
        for i in delegations.indices where delegations[i].status == .delivered && !delegations[i].resentEnter {
            if let at = delegations[i].deliveredAt, Date().timeIntervalSince(at) > 8,
               let session = TerminalRegistry.shared.existing(delegations[i].to) {
                session.view.sendQuietly([0x0D])
                delegations[i].resentEnter = true
            }
        }

        // 1. 回報：同一個交辦人的回報合併成一則送出
        let reportTargets = Set(delegations.filter { $0.status == .reporting }.map(\.from))
        for roleID in reportTargets where prepare(roleID) {
            let items = delegations.filter { $0.from == roleID && $0.status == .reporting }
            let text = items.map(reportMessage).joined(separator: "\n\n")
            deliver(text, to: roleID)
            for d in items {
                if let i = delegations.firstIndex(where: { $0.id == d.id }) { delegations[i].status = .finished }
            }
        }

        // 2. 交辦：每個角色一次只處理一件
        let busyTargets = Set(delegations.filter { $0.status == .delivered || $0.status == .working }.map(\.to))
        var handled = Set<UUID>()
        for d in delegations where d.status == .queued && !busyTargets.contains(d.to) && !handled.contains(d.to) {
            handled.insert(d.to)
            guard prepare(d.to) else { continue }
            deliver(taskMessage(d), to: d.to)
            if let i = delegations.firstIndex(where: { $0.id == d.id }) {
                delegations[i].status = .delivered
                delegations[i].deliveredAt = Date()
            }
        }
    }

    /// 確保對方的終端在執行，並判斷現在能不能送東西進去
    private func prepare(_ roleID: UUID) -> Bool {
        let store = RoleStore.shared
        let registry = TerminalRegistry.shared
        guard let role = store.role(roleID), let session = registry.existing(roleID) else { return false }
        // 終端結束了就重新啟動（claude 會接續原本的對話）；還沒啟動就在背景啟動
        if session.exited {
            store.restartTerminal(roleID)
            return false
        }
        if !session.started {
            session.startIfNeeded(role: role)
            return false
        }
        let now = Date()
        // 等 CLI 真的啟動好：claude 啟動就會送 SessionStart；
        // codex 要送出第一則訊息才有 hooks 事件，所以改看「啟動超過 4 秒、畫面已安靜」
        if !session.hooksActive {
            guard role.agent == .codex, let startedAt = session.startedAt,
                  now.timeIntervalSince(startedAt) > 4 else { return false }
        }
        let state = store.state(roleID)
        guard state == .running(.idle) || state == .running(.done) else {
            waitingSince[roleID] = nil
            return false
        }
        if let last = lastDelivery[roleID], now.timeIntervalSince(last) < 4 { return false }
        // 畫面上是確認視窗（更新、信任資料夾…）就不送：送進去的 Enter 會直接幫你選了預設選項
        if Self.showsDialog(session) { return false }
        // 你正在這個終端打字就先不送
        if now.timeIntervalSince(session.lastInput) < 4 { return false }
        // 畫面還在變就再等一下；等超過 15 秒就不管了
        let since = waitingSince[roleID] ?? now
        waitingSince[roleID] = since
        if now.timeIntervalSince(session.lastOutput) < 1.0 && now.timeIntervalSince(since) < 15 { return false }
        waitingSince[roleID] = nil
        return true
    }

    /// 畫面最下面幾列出現這些字，代表 CLI 正在等你選擇，而不是在輸入框
    private static let dialogMarkers = [
        "Update now", "Skip until next version",          // codex 有新版
        "Trust all and continue",                          // codex 信任 hooks
        "Do you trust the files in this folder",           // claude 信任資料夾
        "Press enter to continue", "Press Enter to continue",
    ]

    private static func showsDialog(_ session: TerminalSession) -> Bool {
        let rows = session.view.terminalStateSnapshot().visibleRows.suffix(16).map(\.text)
        let text = rows.joined(separator: "\n")
        return dialogMarkers.contains { text.localizedCaseInsensitiveContains($0) }
    }

    private func deliver(_ text: String, to roleID: UUID) {
        guard let session = TerminalRegistry.shared.existing(roleID) else { return }
        lastDelivery[roleID] = Date()
        session.view.pasteQuietly(text)
        // 分開送 Enter，避免被當成貼上內容裡的換行
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
            session.view.sendQuietly([0x0D])
        }
    }

    private func taskMessage(_ d: Delegation) -> String {
        let from = RoleStore.shared.role(d.from)?.name ?? "隊友"
        return """
        【AgentParty 交辦 #\(d.id)｜來自「\(from)」】
        \(d.task)

        （完成後請在最後的回覆寫清楚結果，AgentParty 會自動轉交給「\(from)」。）
        """
    }

    private func reportMessage(_ d: Delegation) -> String {
        let to = RoleStore.shared.role(d.to)?.name ?? "隊友"
        let header = d.failed
            ? "【AgentParty 回報 #\(d.id)｜「\(to)」沒有完成你的交辦】"
            : "【AgentParty 回報 #\(d.id)｜「\(to)」完成了你的交辦】"
        var body = d.report ?? ""
        if body.count > Self.inlineReportLimit, let url = saveReport(d, text: body) {
            body = String(body.prefix(1500)) + "\n…\n（回報很長，全文存在：\(url.path)）"
        }
        return header + "\n" + body
    }

    private func saveReport(_ d: Delegation, text: String) -> URL? {
        let base = RoleStore.dataDirectory.appendingPathComponent("reports", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
            let url = base.appendingPathComponent("report-\(d.id)-\(Int(Date().timeIntervalSince1970)).md")
            try text.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            return nil
        }
    }

    // MARK: - 給畫面用

    /// 側欄與標題列顯示的一行交辦狀態；沒有交辦時為 nil
    func note(for roleID: UUID) -> String? {
        let store = RoleStore.shared
        if let incoming = delegations.first(where: { $0.to == roleID && [.queued, .delivered, .working].contains($0.status) }) {
            let from = store.role(incoming.from)?.name ?? "隊友"
            return incoming.status == .queued
                ? "「\(from)」的交辦 #\(incoming.id) 排隊中"
                : "處理「\(from)」的交辦 #\(incoming.id)"
        }
        let outgoing = delegations.filter { $0.from == roleID && [.queued, .delivered, .working, .reporting].contains($0.status) }
        if outgoing.count == 1, let d = outgoing.first {
            return "等「\(store.role(d.to)?.name ?? "隊友")」回報 #\(d.id)"
        }
        if outgoing.count > 1 { return "等 \(outgoing.count) 件交辦回報" }
        return nil
    }

    private static func label(_ d: Delegation) -> String {
        switch d.status {
        case .queued: return "排隊中"
        case .delivered: return "已送達，等對方開始"
        case .working: return "處理中"
        case .reporting: return "做完了，回報排隊中"
        case .finished: return d.failed ? "沒有完成（已回報）" : "已完成（已回報）"
        }
    }

    private static func abbreviate(_ path: String) -> String {
        path.hasPrefix(SessionLauncher.home) ? "~" + path.dropFirst(SessionLauncher.home.count) : path
    }
}
