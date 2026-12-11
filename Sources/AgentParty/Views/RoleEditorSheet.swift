import AppKit
import SwiftUI

/// 進化路線：三個型態並排，還沒達到的顯示剪影
struct EvolutionRoute: View {
    let sprite: SpriteSpec
    let currentStage: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 10) {
            ForEach(1...3, id: \.self) { stage in
                if stage > 1 {
                    Image(systemName: "chevron.right")
                        .foregroundStyle(.tertiary)
                        .padding(.bottom, 22)
                }
                VStack(spacing: 4) {
                    SpriteView(sprite: sprite, state: .running(.idle), pixel: 2, stage: stage)
                        .brightness(stage > currentStage ? -0.35 : 0)
                        .saturation(stage > currentStage ? 0.2 : 1)
                    Text("\(Evolution.name(stage: stage)) · \(Evolution.thresholds[stage - 1]) 次")
                        .font(.caption2)
                        .foregroundStyle(stage == currentStage ? .primary : .secondary)
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
    }
}

struct RoleEditorSheet: View {
    let target: EditorTarget
    let store: RoleStore

    @Environment(\.dismiss) private var dismiss

    @State private var name = ""
    @State private var agent: AgentKind = .claude
    @State private var workdir = ""
    @State private var prompt = ""
    @State private var model = ""
    @State private var permissionMode = ""
    /// nil = 隨機（使用生成器建議的屬性）
    @State private var element: Element?
    /// 新角色預設帥氣；編輯時讀角色原本的風格
    @State private var style: SpriteStyle = .cool
    /// nil = 依名稱決定外型
    @State private var seedOverride: UInt32?
    @State private var errorText: String?

    private static let lastWorkdirKey = "lastWorkdir"

    private var editing: Role? {
        if case .edit(let id) = target { return store.role(id) }
        return nil
    }

    private var previewSeed: UInt32 {
        if let seedOverride { return seedOverride }
        if let editing { return editing.sprite.seed }
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return SpriteGenerator.seed(for: trimmed.isEmpty ? "?" : trimmed)
    }

    private var previewSpec: SpriteSpec {
        let seed = previewSeed
        return SpriteSpec(seed: seed, element: element ?? SpriteGenerator.suggestedElement(seed: seed), style: style)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 16) {
                SpriteView(sprite: previewSpec, state: .running(.idle), pixel: 4, stage: editing?.stage ?? 1)
                VStack(alignment: .leading, spacing: 4) {
                    Text(editing == nil ? "新增角色" : "編輯角色")
                        .font(.title2.weight(.semibold))
                    Text("\(previewSpec.element.label)屬性 · \(style.label)")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("換一隻") { seedOverride = UInt32.random(in: .min ... .max) }
                    .help("重新孵化（只改外型，屬性不變）")
            }
            .padding([.horizontal, .top], 20)

            EvolutionRoute(sprite: previewSpec, currentStage: editing?.stage ?? 1)
                .padding(.horizontal, 20)
                .padding(.top, 12)

            Form {
                TextField("名稱", text: $name, prompt: Text("前端工程師"))

                Picker("CLI", selection: $agent) {
                    ForEach(AgentKind.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)

                LabeledContent("工作資料夾") {
                    HStack {
                        Text(abbreviate(workdir))
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .foregroundStyle(.secondary)
                        Button("選擇…", action: pickFolder)
                    }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("角色設定")
                    TextEditor(text: $prompt)
                        .font(.body)
                        .frame(height: 80)
                        .scrollContentBackground(.hidden)
                        .padding(4)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                    Text(agent == .claude
                         ? "會用 --append-system-prompt 附加到 Claude 的 system prompt。"
                         : "會當作 codex 的第一句 prompt 送出。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                TextField("模型", text: $model, prompt: Text("留空用 CLI 預設，例如 opus、sonnet"))

                if agent == .claude {
                    Picker("權限模式", selection: $permissionMode) {
                        ForEach(PermissionModeOption.all, id: \.value) { Text($0.label).tag($0.value) }
                    }
                }

                Picker("風格", selection: $style) {
                    ForEach(SpriteStyle.allCases) { Text($0.label).tag($0) }
                }
                .pickerStyle(.segmented)

                Picker("屬性", selection: $element) {
                    Text("隨機").tag(Element?.none)
                    ForEach(Element.allCases) { Text($0.label).tag(Element?.some($0)) }
                }
            }
            .formStyle(.grouped)

            VStack(alignment: .leading, spacing: 6) {
                if editing != nil {
                    Text("CLI、資料夾、角色設定、模型、權限的修改，會在重新啟動終端後生效。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let errorText {
                    Text(errorText)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            }
            .padding(.horizontal, 20)

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                // 不用 Return 當快捷鍵，避免在「角色設定」裡換行時誤送出
                Button(editing == nil ? "建立" : "儲存", action: commit)
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent)
            }
            .padding(20)
        }
        .frame(width: 500)
        .onAppear(perform: load)
        .onChange(of: name) { errorText = nil }
    }

    private func load() {
        if let role = editing {
            name = role.name
            agent = role.agent
            workdir = role.workdir
            prompt = role.prompt
            model = role.model ?? ""
            permissionMode = role.permissionMode ?? ""
            element = role.sprite.element
            style = role.sprite.style
        } else {
            let last = UserDefaults.standard.string(forKey: Self.lastWorkdirKey)
            workdir = last.flatMap { FileManager.default.fileExists(atPath: $0) ? $0 : nil } ?? SessionLauncher.home
        }
    }

    private func commit() {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            errorText = "先輸入角色名稱"
            return
        }
        guard !store.nameExists(trimmed, excluding: editing?.id) else {
            errorText = "已經有叫「\(trimmed)」的角色了"
            return
        }
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: workdir, isDirectory: &isDir), isDir.boolValue else {
            errorText = "工作資料夾不存在"
            return
        }

        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let spec = previewSpec

        if var role = editing {
            role.name = trimmed
            role.agent = agent
            role.workdir = workdir
            role.prompt = prompt
            role.model = trimmedModel.isEmpty ? nil : trimmedModel
            role.permissionMode = permissionMode.isEmpty ? nil : permissionMode
            role.sprite = spec
            store.update(role)
        } else {
            store.add(Role(
                name: trimmed,
                agent: agent,
                workdir: workdir,
                prompt: prompt,
                model: trimmedModel.isEmpty ? nil : trimmedModel,
                permissionMode: permissionMode.isEmpty ? nil : permissionMode,
                sprite: spec
            ))
            UserDefaults.standard.set(workdir, forKey: Self.lastWorkdirKey)
        }
        dismiss()
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true
        panel.directoryURL = URL(fileURLWithPath: workdir)
        panel.prompt = "選擇"
        if panel.runModal() == .OK, let url = panel.url {
            workdir = url.path
            errorText = nil
        }
    }

    private func abbreviate(_ path: String) -> String {
        path.hasPrefix(SessionLauncher.home)
            ? "~" + path.dropFirst(SessionLauncher.home.count)
            : path
    }
}
