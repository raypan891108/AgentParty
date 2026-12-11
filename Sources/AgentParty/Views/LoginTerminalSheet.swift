import AppKit
import Observation
import SwiftTerm
import SwiftUI

/// 在設定裡跑的登入流程
enum LoginKind: String, Identifiable {
    /// `claude setup-token`：用瀏覽器登入 Claude 訂閱，拿到一年有效的 token
    case claude
    /// `codex login`：用瀏覽器登入 ChatGPT 帳號
    case codex
    /// `claude update`：下載一次新版，所有角色共用
    case claudeUpdate
    /// `claude auth login`：claude 自己的登入（存在鑰匙圈、會自動更新），所有角色共用
    case claudeLogin

    var id: String { rawValue }

    var agent: AgentKind { self == .codex ? .codex : .claude }

    var arguments: [String] {
        switch self {
        case .claude: return ["setup-token"]
        case .codex: return ["login"]
        case .claudeUpdate: return ["update"]
        case .claudeLogin: return ["auth", "login", "--claudeai"]
        }
    }

    var title: String {
        switch self {
        case .claude: return "登入 Claude 訂閱"
        case .codex: return "登入 Codex（ChatGPT 帳號）"
        case .claudeUpdate: return "更新 Claude CLI"
        case .claudeLogin: return "登入 Claude 帳號"
        }
    }

    var explanation: String {
        switch self {
        case .claude:
            return "會打開瀏覽器，請登入要讓 AgentParty 使用的 Claude 帳號並按「授權」。完成後下面會出現一串 token，AgentParty 會自動存進鑰匙圈，不用自己複製。用量算在這個帳號的訂閱額度，不是 API。"
        case .codex:
            return "會打開瀏覽器，請登入要讓 codex 使用的 ChatGPT 帳號。登入資訊存在 ~/.codex，和 Codex App 共用，換帳號會一起換。"
        case .claudeUpdate:
            return "下載一次新版（約 340 MB），所有角色共用。更新完成後，已經開著的 claude 角色要按 ⇧⌘R 重新啟動才會換成新版。"
        case .claudeLogin:
            return "會打開瀏覽器，請登入你的 Claude 帳號並授權（用的是訂閱額度，不是 API）。登入資訊存在 macOS 鑰匙圈、會自動更新，所有 claude 角色共用。"
        }
    }
}

/// 登入流程的狀態（給畫面用）
@MainActor
@Observable
final class LoginState {
    var finished = false
    var exitCode: Int32?
    var savedToken = false
    var notFound = false
}

/// 跑登入指令的小終端。claude 的 token 一出現在畫面上就自動存進鑰匙圈。
@MainActor
final class LoginTerminal: NSObject, LocalProcessTerminalViewDelegate {
    let kind: LoginKind
    let view: LocalProcessTerminalView
    let state = LoginState()
    private var started = false
    private var lastSaved: String?
    private var scanPending = false

    init(kind: LoginKind) {
        self.kind = kind
        view = LocalProcessTerminalView(frame: NSRect(x: 0, y: 0, width: 780, height: 300))
        super.init()
        // 字小一點，一行才放得下整串 token（約 110 字）
        view.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        view.nativeBackgroundColor = NSColor(srgbRed: 0.10, green: 0.10, blue: 0.11, alpha: 1)
        view.nativeForegroundColor = NSColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1)
        view.processDelegate = self
    }

    func start() {
        guard !started else { return }
        started = true
        guard let exe = SessionLauncher.resolveExecutable(kind.agent) else {
            view.feed(text: "\u{1B}[33m找不到 \(kind.agent.rawValue)，請先安裝。\u{1B}[0m\r\n")
            state.notFound = true
            state.finished = true
            return
        }
        let command = "exec " + ([exe] + kind.arguments).map(SessionLauncher.shellQuote).joined(separator: " ")
        view.feed(text: "\u{1B}[2m$ \(kind.agent.rawValue) \(kind.arguments.joined(separator: " "))\u{1B}[0m\r\n")
        view.setProcessOutputHandler { [weak self] in
            Task { @MainActor in self?.scheduleScan() }
        }
        var environment = SessionLauncher.baseEnvironment()
        // 手動更新時要讓 claude 真的去下載
        if kind == .claudeUpdate { environment.removeAll { $0.hasPrefix("DISABLE_AUTOUPDATER=") } }
        view.startProcess(
            executable: "/bin/zsh",
            args: ["-l", "-c", command],
            environment: environment,
            currentDirectory: SessionLauncher.home
        )
    }

    func stop() {
        if started && !state.finished { view.terminate() }
    }

    // MARK: 抓 token

    private func scheduleScan() {
        guard kind == .claude, !scanPending else { return }
        scanPending = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            self?.scanPending = false
            self?.scanForToken()
        }
    }

    private func scanForToken() {
        guard kind == .claude else { return }
        let snapshot = view.terminalStateSnapshot()
        let rows = snapshot.visibleRows.map(\.text)
        guard let token = Self.extractToken(rows: rows, cols: snapshot.dimensions.cols),
              token.count >= 60, token != lastSaved else { return }
        if ClaudeToken.save(token) {
            lastSaved = token
            state.savedToken = true
        }
    }

    /// 找出 sk-ant-oat… 開頭的 token。CLI 會在終端寬度處硬換行，
    /// 所以這一列寫滿時，接上下一列開頭的 token 字元。
    static func extractToken(rows: [String], cols: Int) -> String? {
        func isTokenChar(_ c: Character) -> Bool {
            c.isASCII && (c.isLetter || c.isNumber || c == "-" || c == "_")
        }
        for (i, row) in rows.enumerated() {
            guard let start = row.range(of: "sk-ant-oat") else { continue }
            var token = String(row[start.lowerBound...].prefix(while: isTokenChar))
            var current = row
            var j = i
            while j + 1 < rows.count {
                let trimmed = current.replacingOccurrences(of: #"\s+$"#, with: "", options: .regularExpression)
                guard trimmed.count >= cols else { break }
                let next = rows[j + 1]
                let continuation = String(next.prefix(while: isTokenChar))
                guard !continuation.isEmpty else { break }
                token += continuation
                current = next
                j += 1
            }
            return token
        }
        return nil
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}
    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {}
    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        scanForToken()
        state.exitCode = exitCode
        state.finished = true
    }
}

private struct LoginTerminalHost: NSViewRepresentable {
    let terminal: LoginTerminal

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        terminal.view.autoresizingMask = [.width, .height]
        container.addSubview(terminal.view)
        DispatchQueue.main.async {
            terminal.view.frame = container.bounds
            terminal.start()
            container.window?.makeFirstResponder(terminal.view)
        }
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

/// 設定裡的登入視窗：上面說明、中間是終端、下面是狀態與按鈕
struct LoginTerminalSheet: View {
    let kind: LoginKind
    let onFinish: () -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var terminal: LoginTerminal

    init(kind: LoginKind, onFinish: @escaping () -> Void) {
        self.kind = kind
        self.onFinish = onFinish
        _terminal = State(initialValue: LoginTerminal(kind: kind))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(kind.title)
                .font(.title3.weight(.semibold))
            Text(kind.explanation)
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            LoginTerminalHost(terminal: terminal)
                .frame(height: 300)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.12)))
            HStack {
                statusLabel
                Spacer()
                Button(terminal.state.finished || terminal.state.savedToken ? "完成" : "取消") {
                    terminal.stop()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 820)
        .onDisappear {
            terminal.stop()
            onFinish()
        }
    }

    @ViewBuilder
    private var statusLabel: some View {
        let state = terminal.state
        if state.savedToken {
            Label("已取得 token 並存進鑰匙圈。已開著的 claude 終端要按 ⇧⌘R 重新啟動才會用新的帳號。", systemImage: "checkmark.circle.fill")
                .foregroundStyle(Color.green)
        } else if state.notFound {
            Label("找不到 \(kind.agent.rawValue)", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(Color.orange)
        } else if state.finished && kind == .claudeLogin {
            if state.exitCode == 0 {
                Label("登入完成。已經開著的 claude 角色要按 ⇧⌘R 重新啟動才會用新的登入。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.green)
            } else {
                Label("登入沒有完成（可以關掉再試一次）", systemImage: "xmark.circle")
                    .foregroundStyle(Color.orange)
            }
        } else if state.finished && kind == .claudeUpdate {
            if state.exitCode == 0 {
                Label("更新流程結束。已經開著的 claude 角色要按 ⇧⌘R 重新啟動才會用新版。", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Color.green)
            } else {
                Label("更新沒有完成（可以關掉再試一次）", systemImage: "xmark.circle")
                    .foregroundStyle(Color.orange)
            }
        } else if state.finished {
            if state.exitCode == 0 {
                Label(kind == .codex ? "登入完成" : "流程結束，但沒有在畫面上找到 token，可以改用「貼上 token」", systemImage: kind == .codex ? "checkmark.circle.fill" : "info.circle")
                    .foregroundStyle(kind == .codex ? Color.green : Color.secondary)
            } else {
                Label("登入沒有完成（可以關掉再試一次）", systemImage: "xmark.circle")
                    .foregroundStyle(Color.orange)
            }
        } else if kind == .claudeUpdate {
            Label("檢查並下載新版中…", systemImage: "arrow.down.circle")
                .foregroundStyle(.secondary)
        } else {
            Label("等你在瀏覽器完成登入…", systemImage: "globe")
                .foregroundStyle(.secondary)
        }
    }
}
