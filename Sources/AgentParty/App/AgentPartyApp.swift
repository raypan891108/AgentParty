import AppKit
import SwiftUI

struct AgentPartyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    init() {
        // 開發用：--export-sheet 只輸出圖鑑 PNG 就結束，不開視窗
        SpriteSheetExporter.runIfRequested()
        IconExporter.runIfRequested()
    }

    var body: some Scene {
        // 用 Window（單一視窗）而不是 WindowGroup：終端 view 只能存在一個視窗裡
        Window("AgentParty", id: "main") {
            ContentView()
                .frame(minWidth: 860, minHeight: 540)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新增角色…") { RoleStore.shared.editorTarget = .new }
                    .keyboardShortcut("n")
            }
            CommandMenu("角色") {
                ForEach(1..<10, id: \.self) { i in
                    Button("切換到第 \(i) 個角色") { RoleStore.shared.select(index: i - 1) }
                        .keyboardShortcut(KeyEquivalent(Character(String(i))), modifiers: .command)
                }
                Divider()
                Button("重新啟動終端") {
                    if let id = RoleStore.shared.selectedID { RoleStore.shared.restartTerminal(id) }
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])
            }
        }

        Settings {
            SettingsView()
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // `swift run` 時沒有 .app bundle，要手動變成一般 App 才會出現在 Dock、拿到鍵盤焦點
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        MainActor.assumeIsolated {
            // 拍示範截圖時（AGENTPARTY_DEMO=1）不要跳出通知權限詢問
            if ProcessInfo.processInfo.environment["AGENTPARTY_DEMO"] == nil {
                Notifier.shared.setUp()
            }
            _ = HookServer.shared.startIfNeeded()
        }
        // 切回 App 時，目前角色的「完成」狀態視為已讀
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { StatusCenter.shared.acknowledgeSelected() }
        }

        // 開發用：設定 AGENTPARTY_SCREEN_DUMP 時，把登入檢查結果也寫進同一個資料夾
        if let dir = ProcessInfo.processInfo.environment["AGENTPARTY_SCREEN_DUMP"] {
            Task { @MainActor in
                let result = await ClaudeAuthCheck.run()
                try? (result.summary + "\n\n" + result.detail)
                    .write(toFile: "\(dir)/auth-status.txt", atomically: true, encoding: .utf8)
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated { TerminalRegistry.shared.terminateAll() }
    }
}

struct ContentView: View {
    @Bindable private var store = RoleStore.shared

    /// 側欄固定寬度
    static let sidebarWidth: CGFloat = 260

    var body: some View {
        // 側欄固定貼在左邊：不用 NavigationSplitView，所以沒有收合按鈕、也不能拖曳收起
        HStack(spacing: 0) {
            SidebarView(store: store)
                .frame(width: Self.sidebarWidth)
            HairLine(axis: .vertical)
            Group {
                if store.roles.isEmpty {
                    EmptyStateView(store: store)
                } else {
                    DetailView(store: store)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // 標題列下方一條線，其餘全部共用同一層毛玻璃
        .overlay(alignment: .top) { HairLine() }
        .background(GlassBackdrop().ignoresSafeArea())
        .background(WindowConfigurator())
        .toolbarBackground(.hidden, for: .windowToolbar)
        .preferredColorScheme(.dark)
        .navigationTitle(store.selectedRole?.name ?? "AgentParty")
        .sheet(item: $store.editorTarget) { target in
            RoleEditorSheet(target: target, store: store)
        }
        .onChange(of: store.selectedID) {
            store.persistSelection()
            StatusCenter.shared.acknowledgeSelected()
        }
        .alert(
            "讀取角色失敗",
            isPresented: Binding(get: { store.loadError != nil }, set: { if !$0 { store.loadError = nil } })
        ) {
            Button("好") { store.loadError = nil }
        } message: {
            Text(store.loadError ?? "")
        }
    }
}
