import AppKit
import SwiftUI

struct SidebarView: View {
    @Bindable var store: RoleStore

    /// 拍說明文件截圖用（AGENTPARTY_DEMO=1）：新版 macOS 的側欄清單用特殊圖層繪製，App 自己拍不到，
    /// 所以示範模式改用一般的捲動列表畫同樣的角色列，並藏起工具列的玻璃按鈕。平常不會用到。
    static let demoMode = ProcessInfo.processInfo.environment["AGENTPARTY_DEMO"] != nil

    /// 平常用系統的側欄清單；示範模式改用一般的捲動列表
    @ViewBuilder
    private var roleList: some View {
        if Self.demoMode {
            // 捲動容器的內容也拍不到，所以直接排列（示範只有幾個角色，放得下）
            VStack(spacing: 0) {
                VStack(spacing: 2) {
                    ForEach(store.roles) { role in
                        RoleRow(
                            role: role,
                            state: store.state(role.id),
                            detail: store.details[role.id],
                            evolution: store.evolutions[role.id]
                        )
                        .padding(.horizontal, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 8)
                                .fill(Color.white.opacity(store.selectedID == role.id ? 0.12 : 0))
                        )
                        .contentShape(Rectangle())
                        .onTapGesture { store.selectedID = role.id }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.top, 8)
                Spacer(minLength: 0)
            }
        } else {
            List(selection: $store.selectedID) {
                ForEach(store.roles) { role in
                    RoleRow(
                        role: role,
                        state: store.state(role.id),
                        detail: store.details[role.id],
                        evolution: store.evolutions[role.id]
                    )
                        .tag(role.id)
                        .contextMenu { RoleMenu(role: role, store: store) }
                }
                .onMove { store.move(from: $0, to: $1) }
            }
            .listStyle(.sidebar)
            .scrollContentBackground(.hidden)
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button {
                store.editorTarget = .new
            } label: {
                Label("新增角色", systemImage: "plus")
            }
            .help("新增角色（⌘N）")
        }
        ToolbarItem(placement: .navigation) {
            SettingsLink {
                Label("設定", systemImage: "gearshape")
            }
            .help("設定：帳號、外觀、進階（⌘,）")
        }
    }

    var body: some View {
        roleList
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                HairLine()
                Button {
                    store.editorTarget = .new
                } label: {
                    Label("新增角色", systemImage: "plus")
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
            }
        }
        .toolbar {
            if !Self.demoMode { toolbarItems }
        }
        .confirmationDialog(
            deleteTitle,
            isPresented: Binding(
                get: { store.pendingDeleteID != nil },
                set: { if !$0 { store.pendingDeleteID = nil } }
            ),
            presenting: store.pendingDeleteID
        ) { id in
            Button("刪除", role: .destructive) { store.delete(id) }
            Button("取消", role: .cancel) {}
        } message: { _ in
            Text("終端會被關閉。對話紀錄仍保留在 CLI 自己的資料夾（~/.claude 或 ~/.codex），不會被刪除。")
        }
    }

    private var deleteTitle: String {
        guard let id = store.pendingDeleteID, let role = store.role(id) else { return "刪除角色？" }
        return "刪除「\(role.name)」？"
    }
}

struct RoleRow: View {
    let role: Role
    let state: RuntimeState
    let detail: String?
    let evolution: EvolutionAnimation?

    /// 最大型態的寬度，讓每一列的名字對齊
    private static let spriteColumn = CGFloat(SpriteGenerator.canvasSize(stage: 3) + 2) * 2

    var body: some View {
        HStack(spacing: 10) {
            SpriteView(sprite: role.sprite, state: state, pixel: 2, stage: role.stage, evolution: evolution)
                .frame(width: Self.spriteColumn)
            VStack(alignment: .leading, spacing: 2) {
                Text(role.name)
                    .fontWeight(.medium)
                    .lineLimit(1)
                subtitle
                    .font(.caption)
                    .lineLimit(1)
                if let note = PartyCenter.shared.note(for: role.id) {
                    PartyNote(text: note)
                        .font(.caption2)
                }
            }
            Spacer(minLength: 4)
            StatusDot(state: state)
        }
        .padding(.vertical, 3)
    }

    @ViewBuilder
    private var subtitle: some View {
        switch state {
        case .running(.working):
            Text(detail.map { "工作中 · \($0)" } ?? "工作中")
                .foregroundStyle(Color.green)
        case .running(.waiting):
            Text("等你回覆")
                .foregroundStyle(Color.orange)
        case .running(.done):
            Text(evolution != nil ? "進化了！" : "完成了")
                .foregroundStyle(Color.blue)
        default:
            Text("\(role.agent.rawValue) · \(role.sprite.element.label)屬性")
                .foregroundStyle(.secondary)
        }
    }
}

struct StatusDot: View {
    let state: RuntimeState

    var body: some View {
        Group {
            switch state {
            case .notStarted:
                Circle().strokeBorder(Color.secondary, lineWidth: 1)
            case .running(let activity):
                Circle().fill(Self.color(activity))
            case .exited:
                Circle().fill(Color.red.opacity(0.75))
            }
        }
        .frame(width: 8, height: 8)
        .help(state.label)
    }

    static func color(_ activity: Activity) -> Color {
        switch activity {
        case .idle: return Color.secondary.opacity(0.6)
        case .working: return .green
        case .waiting: return .orange
        case .done: return .blue
        }
    }
}

struct RoleMenu: View {
    let role: Role
    let store: RoleStore

    var body: some View {
        Button("編輯角色…") { store.editorTarget = .edit(role.id) }
        Button("重新孵化") { store.rehatch(role.id) }
        Divider()
        Button("重新啟動終端") { store.restartTerminal(role.id) }
        Button("開新對話") { store.restartTerminal(role.id, newConversation: true) }
        Button("在 Finder 顯示工作資料夾") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: role.workdir)])
        }
        Divider()
        Button("刪除…", role: .destructive) { store.pendingDeleteID = role.id }
    }
}

/// 交辦狀態：紫色的一行小字，前面是交辦圖示
struct PartyNote: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "arrow.triangle.branch")
            .labelStyle(.titleAndIcon)
            .foregroundStyle(Color.purple.opacity(0.9))
            .lineLimit(1)
    }
}
