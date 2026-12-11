import SwiftUI

struct DetailView: View {
    @Bindable var store: RoleStore

    var body: some View {
        VStack(spacing: 0) {
            if let role = store.selectedRole {
                DetailHeader(
                    role: role,
                    state: store.state(role.id),
                    detail: store.details[role.id],
                    title: store.titles[role.id],
                    evolution: store.evolutions[role.id],
                    store: store
                )
            } else {
                Text("從左邊選一個角色")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 84)
            }
            HairLine()
            ZStack {
                // 永遠保留同一個容器，切換角色時終端不會被重建
                TerminalContainer(
                    roles: store.roles,
                    selectedID: store.selectedID,
                    generation: store.terminalGeneration
                )
                if let role = store.selectedRole, case .exited(let code) = store.state(role.id) {
                    ExitedOverlay(role: role, code: code, store: store)
                }
            }
            .padding(.leading, 6)
        }
    }
}

struct DetailHeader: View {
    let role: Role
    let state: RuntimeState
    let detail: String?
    let title: String?
    let evolution: EvolutionAnimation?
    let store: RoleStore

    var body: some View {
        HStack(spacing: 14) {
            SpriteView(sprite: role.sprite, state: state, pixel: 3, stage: role.stage, evolution: evolution)
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(role.name)
                        .font(.title3.weight(.semibold))
                    if evolution != nil {
                        Text("進化中…")
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(Color.orange)
                    }
                }
                EvolutionProgress(xp: role.xp)
                HStack(spacing: 6) {
                    Text("\(role.sprite.element.label)屬性")
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(role.sprite.tintColor.opacity(0.25), in: Capsule())
                    Text(role.agent.rawValue)
                    Text("·")
                    StatusDot(state: state)
                    Text(detail.map { "\(state.label) · \($0)" } ?? state.label)
                        .lineLimit(1)
                }
                .font(.callout)
                .foregroundStyle(.secondary)
                if let note = PartyCenter.shared.note(for: role.id) {
                    PartyNote(text: note)
                        .font(.caption)
                }
                if let title {
                    Text(title)
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            Spacer()
            Button {
                store.restartTerminal(role.id)
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .help("重新啟動終端（⇧⌘R）")
            Button {
                store.editorTarget = .edit(role.id)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .help("編輯角色")
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

/// 「幼生 ▓▓▓░░ 再 3 次進化」
struct EvolutionProgress: View {
    let xp: Int

    var body: some View {
        let stage = Evolution.stage(xp: xp)
        HStack(spacing: 6) {
            Text(Evolution.name(stage: stage))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 6)
                .padding(.vertical, 1)
                .background(Color.primary.opacity(0.08), in: Capsule())
            ProgressView(value: Evolution.progress(xp: xp))
                .progressViewStyle(.linear)
                .frame(width: 90)
            Group {
                if let next = Evolution.nextThreshold(xp: xp) {
                    Text("完成 \(xp) 次 · 再 \(next - xp) 次進化")
                } else {
                    Text("完成 \(xp) 次 · 已是最終型態")
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
    }
}

struct ExitedOverlay: View {
    let role: Role
    let code: Int32?
    let store: RoleStore

    var body: some View {
        VStack(spacing: 10) {
            if code == 127 {
                Text("找不到 \(role.agent.rawValue) 指令")
                    .font(.headline)
                Text("請先安裝 \(role.agent.rawValue)，並確認在 Terminal 裡可以直接執行。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            } else {
                Text("終端已結束" + (code.map { "（代碼 \($0)）" } ?? ""))
                    .font(.headline)
                Text(role.agent == .claude || role.codexSessionId != nil
                     ? "重新開啟會接續原本的對話。"
                     : "重新開啟會啟動新的 codex。")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("重新開啟") { store.restartTerminal(role.id) }
                    .keyboardShortcut(.defaultAction)
                if role.agent == .claude || role.codexSessionId != nil {
                    Button("開新對話") { store.restartTerminal(role.id, newConversation: true) }
                }
            }
            .padding(.top, 4)
        }
        .padding(20)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .shadow(radius: 12)
    }
}

struct EmptyStateView: View {
    let store: RoleStore

    var body: some View {
        ContentUnavailableView {
            Label("組一支隊伍吧", systemImage: "person.3")
        } description: {
            Text("每個角色都有自己的 claude 或 codex 終端，還有一隻專屬的像素小怪獸。")
        } actions: {
            Button("新增第一個角色") { store.editorTarget = .new }
                .buttonStyle(.borderedProminent)
        }
    }
}
