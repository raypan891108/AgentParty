import AppKit
import SwiftUI

/// 設定視窗（⌘,）：帳號、外觀、進階三個分頁
struct SettingsView: View {
    @AppStorage("settingsTab") private var tab = SettingsTab.accounts.rawValue

    var body: some View {
        TabView(selection: $tab) {
            AccountsSettingsView()
                .tabItem { Label("帳號", systemImage: "person.crop.circle") }
                .tag(SettingsTab.accounts.rawValue)
            AppearanceSettingsView()
                .tabItem { Label("外觀", systemImage: "paintpalette") }
                .tag(SettingsTab.appearance.rawValue)
            AdvancedSettingsView()
                .tabItem { Label("進階", systemImage: "gearshape.2") }
                .tag(SettingsTab.advanced.rawValue)
        }
        .frame(width: 560)
        .preferredColorScheme(.dark)
    }
}

enum SettingsTab: String {
    case accounts, appearance, advanced
}

// MARK: - 帳號

/// Claude 與 Codex 的帳號：看目前登入的是誰、用瀏覽器登入或切換、登出
struct AccountsSettingsView: View {
    @State private var claude = ClaudeAccount()
    @State private var codex = CodexAccount()
    @State private var login: LoginKind?
    @State private var showPaste = false
    @State private var tokenInput = ""
    @State private var claudeMessage: String?
    @State private var confirmClearToken = false
    @State private var confirmCodexLogout = false
    @State private var confirmClaudeLogout = false
    @AppStorage(ClaudeAuthMode.key) private var authModeRaw = ClaudeAuthMode.cliLogin.rawValue

    private var authMode: Binding<ClaudeAuthMode> {
        Binding(
            get: { ClaudeAuthMode(rawValue: authModeRaw) ?? .cliLogin },
            set: { authModeRaw = $0.rawValue }
        )
    }

    var body: some View {
        Form {
            claudeSection
            codexSection
            Section {
                Label("換了帳號之後，已經開著的終端要按 ⇧⌘R 重新啟動，才會用新的帳號。", systemImage: "info.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .frame(height: 600)
        .task { await refreshAll() }
        .sheet(item: $login) { kind in
            LoginTerminalSheet(kind: kind) {
                Task { await refreshAll() }
            }
        }
        .confirmationDialog("清除 AgentParty 的 Claude token？", isPresented: $confirmClearToken) {
            Button("清除", role: .destructive) {
                ClaudeToken.clearOwn()
                claudeMessage = "已清除。"
                Task { await claude.refresh() }
            }
        } message: {
            Text("只會刪掉 AgentParty 存在鑰匙圈的 token，不會登出你的 Claude 帳號。")
        }
        .confirmationDialog("登出 Claude？", isPresented: $confirmClaudeLogout) {
            Button("登出", role: .destructive) {
                Task { await claude.logout() }
            }
        } message: {
            Text("所有 claude 角色，以及你在終端裡用的 claude，都會被登出，之後要重新登入。")
        }
        .confirmationDialog("登出 Codex？", isPresented: $confirmCodexLogout) {
            Button("登出", role: .destructive) {
                Task { await codex.logout() }
            }
        } message: {
            Text("codex 的登入存在 ~/.codex，和 Codex App 共用，登出後兩邊都要重新登入。")
        }
    }

    private func refreshAll() async {
        async let a: Void = claude.refresh()
        async let b: Void = codex.refresh()
        _ = await (a, b)
    }

    // MARK: Claude

    private var claudeSection: some View {
        Section {
            Picker("登入方式", selection: authMode) {
                ForEach(ClaudeAuthMode.allCases) { Text($0.label).tag($0) }
            }
            .onChange(of: authModeRaw) {
                claudeMessage = "登入方式已更改。已經開著的 claude 角色要按 ⇧⌘R 重新啟動才會套用。"
                Task { await claude.refresh() }
            }

            LabeledContent("狀態") {
                StatusText(text: claude.statusText, ok: claude.loggedIn, busy: claude.checking)
            }
            if let email = claude.email {
                LabeledContent("帳號", value: email)
            }

            if authMode.wrappedValue == .cliLogin {
                cliLoginControls
            } else {
                tokenControls
            }

            if let claudeMessage {
                Text(claudeMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        } header: {
            Text("Claude")
        }
    }

    /// claude 自己的登入：用瀏覽器登入、登出
    @ViewBuilder
    private var cliLoginControls: some View {
        HStack {
            Button(claude.loggedIn == true ? "換帳號…" : "用瀏覽器登入…") { login = .claudeLogin }
                .help("執行 claude auth login，用瀏覽器登入你的 Claude 帳號")
            Spacer()
            Button("重新檢查") { Task { await claude.refresh() } }
                .disabled(claude.checking)
            Button("登出…", role: .destructive) { confirmClaudeLogout = true }
                .disabled(claude.loggedIn != true)
        }
        Text("所有 claude 角色共用 claude 自己的登入（存在鑰匙圈、會自動更新）。被登出時，在任何一個角色輸入 /login，或按上面的按鈕登入一次，所有角色就都恢復了。")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// 訂閱 token：AgentParty 注入同一組 token 給所有角色
    @ViewBuilder
    private var tokenControls: some View {
            LabeledContent("使用的 token", value: claude.tokenText)

            HStack {
                Button(claude.hasToken ? "換帳號…" : "用瀏覽器登入…") { login = .claude }
                    .help("執行 claude setup-token，用瀏覽器登入後自動存下 token")
                Button(showPaste ? "收起" : "貼上 token…") { showPaste.toggle() }
                Spacer()
                Button("重新檢查") { Task { await claude.refresh() } }
                    .disabled(claude.checking)
                Button("清除…", role: .destructive) { confirmClearToken = true }
                    .disabled(ClaudeToken.source != "AgentParty")
                    .help("刪除 AgentParty 存在鑰匙圈的 token")
            }

            if showPaste {
                HStack {
                    SecureField("Token", text: $tokenInput, prompt: Text("貼上 claude setup-token 產生的 token"))
                    Button("儲存") { saveToken() }
                        .disabled(tokenInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Text("AgentParty 把同一組「訂閱 token」交給所有 claude 角色（不是 API key，用量算在訂閱額度）。這組 token 的優先順序比 claude 自己的登入高，被撤銷時所有角色都會出錯，在角色裡 /login 也救不回來，要回來這裡換一組。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
    }

    private func saveToken() {
        let token = tokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.hasPrefix("sk-ant-") else {
            claudeMessage = "這看起來不像 claude setup-token 產生的 token（應該是 sk-ant-oat 開頭）。"
            return
        }
        claudeMessage = ClaudeToken.save(token) ? "已儲存。" : "儲存到鑰匙圈失敗。"
        tokenInput = ""
        showPaste = false
        Task { await claude.refresh() }
    }

    // MARK: Codex

    private var codexSection: some View {
        Section {
            LabeledContent("狀態") {
                StatusText(text: codex.statusText, ok: codex.installed ? codex.loggedIn : false, busy: codex.checking)
            }
            if let email = codex.email {
                LabeledContent("帳號", value: codex.name.map { "\($0)（\(email)）" } ?? email)
            }

            HStack {
                Button(codex.loggedIn == true ? "換帳號…" : "用瀏覽器登入…") { login = .codex }
                    .disabled(!codex.installed)
                    .help("執行 codex login，用瀏覽器登入 ChatGPT 帳號")
                Spacer()
                Button("重新檢查") { Task { await codex.refresh() } }
                    .disabled(codex.checking)
                Button("登出…", role: .destructive) { confirmCodexLogout = true }
                    .disabled(codex.loggedIn != true)
            }

            Text("codex 用 ChatGPT 帳號登入（用量算在 ChatGPT 方案），登入資訊存在 ~/.codex，和 Codex App 共用。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text("Codex")
        }
    }
}

/// 狀態文字：綠色打勾＝已登入、橘色驚嘆號＝未登入、檢查中顯示轉圈
private struct StatusText: View {
    let text: String
    let ok: Bool?
    let busy: Bool

    var body: some View {
        HStack(spacing: 6) {
            if busy {
                ProgressView().controlSize(.small)
            } else if let ok {
                Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .foregroundStyle(ok ? Color.green : Color.orange)
            }
            Text(text)
                .textSelection(.enabled)
        }
    }
}

// MARK: - 外觀

struct AppearanceSettingsView: View {
    var body: some View {
        Form {
            AppearanceSection()
        }
        .formStyle(.grouped)
        .frame(height: 300)
    }
}

/// 背景顏色調色盤、濃度、預設配色
struct AppearanceSection: View {
    private var appearance: AppearanceSettings { AppearanceSettings.shared }

    var body: some View {
        Section("背景") {
            ColorPicker("背景顏色", selection: appearance.colorBinding, supportsOpacity: false)

            LabeledContent("顏色濃度") {
                HStack {
                    Slider(value: appearance.opacityBinding, in: 0...1)
                        .frame(width: 180)
                    Text("\(Int((appearance.tintOpacity * 100).rounded()))%")
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }

            LabeledContent("預設配色") {
                HStack(spacing: 8) {
                    ForEach(AppearanceSettings.presets) { preset in
                        Button {
                            appearance.apply(preset)
                        } label: {
                            Circle()
                                .fill(Color(hex: preset.hex))
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle().strokeBorder(
                                        appearance.isCurrent(preset) ? Color.white : Color.white.opacity(0.25),
                                        lineWidth: appearance.isCurrent(preset) ? 2 : 1
                                    )
                                )
                        }
                        .buttonStyle(.plain)
                        .help(preset.name)
                    }
                }
            }

            Text("濃度越低越透明，越高越接近純色。文字是白色，建議選深一點的顏色。")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - 進階

struct AdvancedSettingsView: View {
    @AppStorage(PartyCenter.enabledKey) private var partyEnabled = true
    @State private var claudeVersion = "讀取中…"
    @State private var codexVersion = "讀取中…"
    @State private var updating: LoginKind?

    var body: some View {
        Form {
            Section("CLI 版本與更新") {
                LabeledContent("Claude") {
                    HStack {
                        Text(claudeVersion)
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Button("更新…") { updating = .claudeUpdate }
                    }
                }
                LabeledContent("Codex") {
                    Text(codexVersion)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                Text("AgentParty 啟動的 claude 不會自己在背景下載新版：每個 claude 會各自下載一次（約 340 MB），角色一多很吃網路。需要新版時按「更新…」下載一次就好。codex 是用 sudo 安裝的，更新請在終端執行 sudo npm install -g @openai/codex。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("交辦") {
                Toggle("讓角色互相交辦工作（claude、codex 都可以）", isOn: $partyEnabled)
                Text("關掉後，之後啟動的終端不會掛上交辦工具，已經開著的終端呼叫時也會被拒絕。交辦鏈最多 \(PartyCenter.maxDepth) 層，每個角色最多 \(PartyCenter.maxQueued) 件排隊。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Section("狀態偵測") {
                LabeledContent("hooks 伺服器") {
                    if let port = HookServer.shared.startIfNeeded() {
                        Text("執行中（127.0.0.1:\(String(port))）")
                    } else {
                        Text("沒有啟動（\(String(HookServer.portRange.lowerBound))–\(String(HookServer.portRange.upperBound)) 都被占用），改用終端輸出判斷狀態")
                            .foregroundStyle(Color.orange)
                    }
                }
            }

            Section("資料") {
                PathRow(title: "角色設定", url: RoleStore.dataDirectory)
                PathRow(title: "拖放進來的圖片", url: Self.dropsFolder)
            }
        }
        .formStyle(.grouped)
        .frame(height: 520)
        .task { await loadVersions() }
        .sheet(item: $updating) { kind in
            LoginTerminalSheet(kind: kind) {
                Task { await loadVersions() }
            }
        }
    }

    private func loadVersions() async {
        claudeVersion = await Self.version(of: .claude)
        codexVersion = await Self.version(of: .codex)
    }

    /// 執行 `<cli> --version`，只留第一行
    private static func version(of agent: AgentKind) async -> String {
        guard let exe = SessionLauncher.resolveExecutable(agent) else { return "找不到 \(agent.rawValue)" }
        let output = await CLIRunner.run(exe, ["--version"], environment: CLIRunner.environment())
        let line = output.text.split(separator: "\n").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
        return output.status == 0 && !line.isEmpty ? line : "無法讀取版本"
    }

    private static var dropsFolder: URL {
        (FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory()))
            .appendingPathComponent("AgentParty/Drops", isDirectory: true)
    }
}

/// 一個資料夾路徑＋「在 Finder 中顯示」
private struct PathRow: View {
    let title: String
    let url: URL

    var body: some View {
        LabeledContent(title) {
            HStack {
                Text(url.path.replacingOccurrences(of: SessionLauncher.home, with: "~"))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                Button("在 Finder 中顯示") {
                    try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
        }
    }
}
