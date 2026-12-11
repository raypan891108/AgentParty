import AppKit
import Foundation
import Observation

enum EditorTarget: Identifiable, Equatable {
    case new
    case edit(UUID)

    var id: String {
        switch self {
        case .new: return "new"
        case .edit(let id): return id.uuidString
        }
    }
}

/// 角色清單與執行狀態。角色存在 ~/Library/Application Support/AgentParty/roles.json
@MainActor
@Observable
final class RoleStore {
    static let shared = RoleStore()

    var roles: [Role] = []
    var selectedID: UUID?
    /// 請用 setRuntime 修改，才會同步更新 Dock 徽章
    private(set) var runtime: [UUID: RuntimeState] = [:]
    /// 狀態的補充說明，例如正在用的工具、權限詢問的內容
    var details: [UUID: String] = [:]
    /// CLI 透過 OSC 設定的終端標題（Claude Code 會顯示目前任務）
    var titles: [UUID: String] = [:]
    /// 正在播放進化動畫的角色
    var evolutions: [UUID: EvolutionAnimation] = [:]
    /// 終端被移除或重建時遞增，讓 TerminalContainer 重新同步
    var terminalGeneration = 0
    var editorTarget: EditorTarget?
    var pendingDeleteID: UUID?
    var loadError: String?

    @ObservationIgnored private let fileURL: URL
    /// roles.json 所在的資料夾（交辦的長篇回報也存在這裡的 reports/）
    static var dataDirectory: URL { shared.fileURL.deletingLastPathComponent() }
    @ObservationIgnored private let selectionKey = "selectedRoleID"

    private init() {
        // 開發用：AGENTPARTY_DATA_DIR 可以指定另一個資料夾，測試時不動到正式的角色
        let base = ProcessInfo.processInfo.environment["AGENTPARTY_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("AgentParty", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        fileURL = base.appendingPathComponent("roles.json")
        load()
        if let saved = UserDefaults.standard.string(forKey: selectionKey),
           let id = UUID(uuidString: saved), roles.contains(where: { $0.id == id }) {
            selectedID = id
        } else {
            selectedID = roles.first?.id
        }
    }

    // MARK: 查詢

    var selectedRole: Role? { roles.first { $0.id == selectedID } }

    func role(_ id: UUID) -> Role? { roles.first { $0.id == id } }

    func state(_ id: UUID) -> RuntimeState { runtime[id] ?? .notStarted }

    func nameExists(_ name: String, excluding: UUID?) -> Bool {
        roles.contains { $0.name == name && $0.id != excluding }
    }

    // MARK: 修改

    func add(_ role: Role) {
        roles.append(role)
        selectedID = role.id
        save()
    }

    func update(_ role: Role) {
        guard let i = roles.firstIndex(where: { $0.id == role.id }) else { return }
        roles[i] = role
        save()
    }

    func delete(_ id: UUID) {
        guard let i = roles.firstIndex(where: { $0.id == id }) else { return }
        TerminalRegistry.shared.remove(id)
        roles.remove(at: i)
        setRuntime(id, nil)
        titles[id] = nil
        if selectedID == id {
            selectedID = roles.isEmpty ? nil : roles[min(i, roles.count - 1)].id
        }
        terminalGeneration += 1
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        roles.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// 重新孵化：換一個 seed（外型改變，屬性保留）
    func rehatch(_ id: UUID) {
        guard let i = roles.firstIndex(where: { $0.id == id }) else { return }
        roles[i].sprite.seed = UInt32.random(in: .min ... .max)
        save()
    }

    func select(index: Int) {
        guard roles.indices.contains(index) else { return }
        selectedID = roles[index].id
    }

    /// 關掉目前的終端，下次顯示時重新啟動。newConversation = true 會換新的 session id。
    func restartTerminal(_ id: UUID, newConversation: Bool = false) {
        if newConversation, let i = roles.firstIndex(where: { $0.id == id }) {
            roles[i].sessionId = UUID()
            roles[i].codexSessionId = nil
            save()
        }
        TerminalRegistry.shared.remove(id)
        setRuntime(id, .notStarted)
        titles[id] = nil
        terminalGeneration += 1
    }

    /// 修改執行狀態（nil = 移除），並更新 Dock 徽章與補充說明
    func setRuntime(_ id: UUID, _ state: RuntimeState?, detail: String? = nil) {
        if runtime[id] != state { runtime[id] = state }
        if details[id] != detail { details[id] = detail }
        let count = runtime.values.filter(\.needsAttention).count
        let label = count > 0 ? "\(count)" : nil
        if NSApplication.shared.dockTile.badgeLabel != label {
            NSApplication.shared.dockTile.badgeLabel = label
        }
    }

    /// 加經驗值；如果因此進化，播放進化動畫並回傳新的階段
    @discardableResult
    func addXP(_ id: UUID, amount: Int = 1) -> Int? {
        guard let i = roles.firstIndex(where: { $0.id == id }) else { return nil }
        return setXP(id, roles[i].xp + amount)
    }

    /// 直接設定經驗值（開發測試也會用到）；升階時播放進化動畫並回傳新的階段
    @discardableResult
    func setXP(_ id: UUID, _ xp: Int) -> Int? {
        guard let i = roles.firstIndex(where: { $0.id == id }) else { return nil }
        let oldStage = roles[i].stage
        roles[i].xp = max(0, xp)
        save()
        let newStage = roles[i].stage
        guard newStage > oldStage else { return nil }
        let animation = EvolutionAnimation(from: oldStage, start: Date())
        evolutions[id] = animation
        DispatchQueue.main.asyncAfter(deadline: .now() + EvolutionAnimation.duration + 0.3) { [weak self] in
            if self?.evolutions[id] == animation { self?.evolutions[id] = nil }
        }
        return newStage
    }

    func persistSelection() {
        UserDefaults.standard.set(selectedID?.uuidString, forKey: selectionKey)
    }

    // MARK: 存取檔案

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            roles = try decoder.decode([Role].self, from: data)
        } catch {
            // 讀不懂就先備份，避免下次存檔把資料蓋掉
            let stamp = Int(Date().timeIntervalSince1970)
            let backup = fileURL.deletingLastPathComponent().appendingPathComponent("roles.json.bak-\(stamp)")
            try? FileManager.default.moveItem(at: fileURL, to: backup)
            loadError = "roles.json 讀取失敗，已備份成 \(backup.lastPathComponent)"
        }
    }

    func save() {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(roles).write(to: fileURL, options: .atomic)
        } catch {
            NSLog("AgentParty: 儲存 roles.json 失敗：\(error)")
        }
    }
}
