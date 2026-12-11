import AppKit
import SwiftTerm

/// SwiftTerm 的終端，多記錄使用者輸入的時間，並自己畫輸入法的組字框。
final class PartyTerminalView: LocalProcessTerminalView {
    var onUserInput: (() -> Void)?

    override func send(source: TerminalView, data: ArraySlice<UInt8>) {
        onUserInput?()
        super.send(source: source, data: data)
    }

    /// App 自己送進去的輸入（交辦、回報）：不算成使用者在打字
    func sendQuietly(_ bytes: [UInt8]) {
        super.send(source: self, data: bytes[...])
    }

    /// 當成貼上的文字送進去（CLI 開了 bracketed paste 就包起來，換行不會被當成送出）
    func pasteQuietly(_ text: String) {
        if terminalStateSnapshot().bracketedPasteMode {
            sendQuietly(EscapeSequences.bracketedPasteStart + Array(text.utf8) + EscapeSequences.bracketedPasteEnd)
        } else {
            sendQuietly(Array(text.replacingOccurrences(of: "\n", with: " ").utf8))
        }
    }

    // MARK: 輸入法組字
    //
    // SwiftTerm 內建的組字預覽是透明背景，底下 claude 自己畫的游標方塊會透上來壓住文字。
    // 這裡讓 SwiftTerm 照常處理輸入法狀態（選字才會正常），只把它的預覽藏起來，
    // 改畫一個有深色底、白字、底線的組字框，蓋在游標位置上。

    private var compositionView: CompositionView?
    private var markedString = ""

    override func setMarkedText(_ string: Any, selectedRange: NSRange, replacementRange: NSRange) {
        markedString = (string as? NSAttributedString)?.string ?? (string as? String) ?? ""
        super.setMarkedText(string, selectedRange: selectedRange, replacementRange: replacementRange)
        refreshComposition()
    }

    override func unmarkText() {
        super.unmarkText()
        markedString = ""
        refreshComposition()
    }

    override func insertText(_ string: Any, replacementRange: NSRange) {
        super.insertText(string, replacementRange: replacementRange)
        markedString = ""
        refreshComposition()
    }

    private func refreshComposition() {
        for view in subviews where NSStringFromClass(type(of: view)).contains("DictationOverlayTextView") {
            view.isHidden = true
        }
        guard hasMarkedText(), !markedString.isEmpty, let window else {
            compositionView?.removeFromSuperview()
            compositionView = nil
            return
        }
        let comp = compositionView ?? {
            let v = CompositionView()
            addSubview(v, positioned: .above, relativeTo: nil)
            compositionView = v
            return v
        }()
        comp.update(text: markedString, font: font)

        // 游標位置：firstRect 回傳螢幕座標，轉回這個 view 的座標
        let screenRect = firstRect(forCharacterRange: NSRange(location: 0, length: 0), actualRange: nil)
        let caret = convert(window.convertFromScreen(screenRect), from: nil)
        let size = comp.fittingSize
        let height = max(size.height, caret.height)
        let x = min(max(0, caret.minX), max(0, bounds.width - size.width - 4))
        comp.frame = NSRect(x: x, y: caret.minY + (caret.height - height) / 2, width: size.width, height: height)
    }

    // MARK: 拖放檔案、貼上圖片
    //
    // - 從 Finder 拖檔案進來：和 macOS 終端機一樣，填入跳脫過的完整路徑（多個檔案以空白分開）。
    //   claude 看到圖片路徑會自動附加成圖片。
    // - 從其他 App 拖進來的是圖片資料或「檔案承諾」（例如照片 App）：先存到暫存資料夾，再填入路徑。
    // - ⌘V：剪貼簿是 Finder 複製的檔案 → 填入完整路徑；只有圖片、沒有文字 → 送 Control+V，
    //   讓 claude／codex 自己讀剪貼簿附加圖片。

    private static let dropTypes: [NSPasteboard.PasteboardType] =
        [.fileURL, .png, .tiff] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    private var dropOverlay: DropOverlayView?

    func enableFileDrop() {
        registerForDraggedTypes(Self.dropTypes)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard Self.canAccept(sender.draggingPasteboard) else { return [] }
        showDropOverlay(true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Self.canAccept(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        showDropOverlay(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        showDropOverlay(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        showDropOverlay(false)
        window?.makeFirstResponder(self)
        return acceptFiles(from: sender.draggingPasteboard)
    }

    override func paste(_ sender: Any) {
        let pb = NSPasteboard.general
        // Finder 複製的檔案：剪貼簿裡的文字只有檔名，改填完整路徑
        if let urls = Self.fileURLs(in: pb), !urls.isEmpty {
            insertPaths(urls)
            return
        }
        // 只有圖片、沒有文字（例如截圖到剪貼簿）：送 Control+V，讓 CLI 自己讀剪貼簿
        if pb.string(forType: .string) == nil, NSImage.canInit(with: pb) {
            send(source: self, data: [0x16][...])
            return
        }
        super.paste(sender)
    }

    /// 處理拖進來（或開發用測試送進來）的內容；能處理就回傳 true
    @discardableResult
    func acceptFiles(from pb: NSPasteboard) -> Bool {
        if let urls = Self.fileURLs(in: pb), !urls.isEmpty {
            insertPaths(urls)
            return true
        }
        if let receivers = pb.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver],
           !receivers.isEmpty, let folder = Self.newDropFolder() {
            // 檔案承諾是非同步的：全部收到後一次填入
            let collector = PromiseCollector()
            let group = DispatchGroup()
            for receiver in receivers {
                group.enter()
                receiver.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: .main) { url, error in
                    if error == nil { collector.urls.append(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) { [weak self] in
                self?.insertPaths(collector.urls.sorted { $0.path < $1.path })
            }
            return true
        }
        if let url = Self.saveImage(from: pb) {
            insertPaths([url])
            return true
        }
        return false
    }

    /// 把路徑當成貼上的文字送進 CLI（後面補一個空白，和終端機拖放一樣）
    func insertPaths(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let text = urls.map { Self.shellEscape($0.path) }.joined(separator: " ") + " "
        var bytes = Array(text.utf8)
        // CLI 開了 bracketed paste 就包起來，讓它知道這是貼上的內容（claude 靠這個辨認圖片路徑）
        if terminalStateSnapshot().bracketedPasteMode {
            bytes = EscapeSequences.bracketedPasteStart + bytes + EscapeSequences.bracketedPasteEnd
        }
        send(source: self, data: bytes[...])
    }

    /// 和 macOS 終端機一樣，在 shell 特殊字元（含空白）前面加反斜線；中文等其他字元不動
    static func shellEscape(_ path: String) -> String {
        let special = Set(" \t!\"#$&'()*,;<>?[\\]^`{|}~")
        var out = ""
        for ch in path {
            if special.contains(ch) { out.append("\\") }
            out.append(ch)
        }
        return out
    }

    private static func fileURLs(in pb: NSPasteboard) -> [URL]? {
        pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
    }

    private static func canAccept(_ pb: NSPasteboard) -> Bool {
        pb.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
            || pb.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
            || NSImage.canInit(with: pb)
    }

    /// 拖進來的檔案暫存在 ~/Library/Caches/AgentParty/Drops/<時間>-<隨機>/
    private static func newDropFolder() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = "\(formatter.string(from: Date()))-\(UUID().uuidString.prefix(4))"
        let folder = caches.appendingPathComponent("AgentParty/Drops/\(name)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            return folder
        } catch {
            return nil
        }
    }

    /// 圖片資料存成 PNG
    private static func saveImage(from pb: NSPasteboard) -> URL? {
        var png = pb.data(forType: .png)
        if png == nil, let tiff = pb.data(forType: .tiff) ?? NSImage(pasteboard: pb)?.tiffRepresentation {
            png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])
        }
        guard let png, let folder = newDropFolder() else { return nil }
        let url = folder.appendingPathComponent("image.png")
        do {
            try png.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    private func showDropOverlay(_ show: Bool) {
        if show {
            guard dropOverlay == nil else { return }
            let overlay = DropOverlayView(frame: bounds.insetBy(dx: 8, dy: 8))
            overlay.autoresizingMask = [.width, .height]
            addSubview(overlay, positioned: .above, relativeTo: nil)
            dropOverlay = overlay
        } else {
            dropOverlay?.removeFromSuperview()
            dropOverlay = nil
        }
    }
}

/// 收集非同步收到的檔案（都在主執行緒上操作）
private final class PromiseCollector {
    var urls: [URL] = []
}

/// 拖檔案進終端時的提示框：特徵色的框線，中間一行說明。不攔截滑鼠與拖放。
final class DropOverlayView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.borderWidth = 2
        layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.85).cgColor
        layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.10).cgColor

        let label = NSTextField(labelWithString: "放開即可附加檔案（會填入檔案路徑）")
        label.font = .systemFont(ofSize: 14, weight: .semibold)
        label.textColor = .white
        label.alignment = .center
        label.wantsLayer = true
        label.translatesAutoresizingMaskIntoConstraints = false

        let pill = NSView()
        pill.wantsLayer = true
        pill.layer?.cornerRadius = 8
        pill.layer?.backgroundColor = NSColor(srgbRed: 0.12, green: 0.12, blue: 0.14, alpha: 0.92).cgColor
        pill.translatesAutoresizingMaskIntoConstraints = false
        pill.addSubview(label)
        addSubview(pill)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: pill.leadingAnchor, constant: 14),
            label.trailingAnchor.constraint(equalTo: pill.trailingAnchor, constant: -14),
            label.topAnchor.constraint(equalTo: pill.topAnchor, constant: 8),
            label.bottomAnchor.constraint(equalTo: pill.bottomAnchor, constant: -8),
            pill.centerXAnchor.constraint(equalTo: centerXAnchor),
            pill.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

/// 輸入法組字框：深色底、白字、細底線
final class CompositionView: NSView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor(srgbRed: 0.20, green: 0.20, blue: 0.22, alpha: 0.98).cgColor
        layer?.cornerRadius = 3
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.18).cgColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 3),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -3),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    func update(text: String, font: NSFont) {
        label.attributedStringValue = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: NSColor.white,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: NSColor.white.withAlphaComponent(0.7),
        ])
        needsLayout = true
        layoutSubtreeIfNeeded()
    }

    override var fittingSize: NSSize {
        let labelSize = label.fittingSize
        return NSSize(width: labelSize.width + 6, height: labelSize.height + 2)
    }
}

/// 一個角色的終端與其 CLI 行程
@MainActor
final class TerminalSession: NSObject, LocalProcessTerminalViewDelegate {
    let roleID: UUID
    let view: PartyTerminalView
    private(set) var started = false
    private(set) var exited = false
    /// 收到過 hooks 事件後，狀態改由 hooks 決定，不再用輸出判斷
    var hooksActive = false
    var lastOutput = Date.distantPast
    var lastInput = Date.distantPast
    /// 什麼時候啟動的（codex 還沒送過訊息前沒有 hooks 事件，用這個判斷有沒有啟動好）
    var startedAt: Date?

    init(roleID: UUID) {
        self.roleID = roleID
        view = PartyTerminalView(frame: NSRect(x: 0, y: 0, width: 800, height: 500))
        super.init()
        view.autoresizingMask = [.width, .height]
        view.font = NSFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        // 背景色仍是深灰（claude 詢問終端背景色時會回報這個），
        // 但預設背景完全透明，讓視窗的毛玻璃透出來
        view.nativeBackgroundColor = NSColor(srgbRed: 0.15, green: 0.15, blue: 0.16, alpha: 1)
        view.nativeForegroundColor = NSColor(srgbRed: 0.93, green: 0.93, blue: 0.94, alpha: 1)
        view.backgroundOpacity = 0
        view.processDelegate = self
        view.enableFileDrop()
        view.onUserInput = { [weak self] in self?.lastInput = Date() }
        let id = roleID
        view.setProcessOutputHandler {
            Task { @MainActor in TerminalRegistry.shared.noteOutput(id) }
        }
    }

    /// view 有實際尺寸後才啟動，避免 PTY 一開始是 0×0
    func startIfNeeded(role: Role) {
        guard !started, view.bounds.width > 40, view.bounds.height > 40 else { return }
        started = true
        startedAt = Date()
        let cmd = SessionLauncher.command(for: role)
        view.feed(text: "\u{1B}[2m$ \(cmd.display)\u{1B}[0m\r\n")
        if !cmd.executableFound {
            view.feed(text: "\u{1B}[33m在常見位置找不到 \(role.agent.rawValue)，改用登入 shell 的 PATH 尋找…\u{1B}[0m\r\n")
        }
        if role.agent == .claude {
            if ClaudeAuthMode.current == .cliLogin {
                view.feed(text: "\u{1B}[2m（使用 claude 自己的登入；被登出時在任一個角色輸入 /login，所有角色都會一起恢復）\u{1B}[0m\r\n")
            } else if let source = cmd.tokenSource {
                view.feed(text: "\u{1B}[2m（使用 Claude 訂閱 token 登入，來源：\(source)）\u{1B}[0m\r\n")
            } else {
                view.feed(text: "\u{1B}[33m找不到 Claude 訂閱 token：請到「設定」（⌘,）→ 帳號換一組 token，或把登入方式改成「claude 自己的登入」。\u{1B}[0m\r\n")
            }
        }
        view.startProcess(
            executable: "/bin/zsh",
            args: ["-l", "-c", cmd.shellCommand],
            environment: cmd.environment,
            currentDirectory: role.workdir
        )
        RoleStore.shared.setRuntime(roleID, .running(.idle))

        // 工作資料夾在「桌面／文件／下載」時，macOS 會先跳隱私權對話框，
        // 使用者按下之前 shell 會卡住、畫面一片空白，所以 5 秒後給個提示。
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, TerminalRegistry.shared.existing(self.roleID) === self,
                  !self.exited, self.lastOutput == .distantPast else { return }
            self.view.feed(text: "\u{1B}[33m（一直沒有畫面？請檢查 macOS 是否跳出「允許存取資料夾」的權限對話框）\u{1B}[0m\r\n")
        }
    }

    func terminate() {
        guard started, !exited else { return }
        view.terminate()
    }

    // MARK: LocalProcessTerminalViewDelegate

    func sizeChanged(source: LocalProcessTerminalView, newCols: Int, newRows: Int) {}

    func setTerminalTitle(source: LocalProcessTerminalView, title: String) {
        guard TerminalRegistry.shared.existing(roleID) === self else { return }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        RoleStore.shared.titles[roleID] = trimmed.isEmpty ? nil : trimmed
    }

    func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}

    func processTerminated(source: TerminalView, exitCode: Int32?) {
        exited = true
        // 已被「重新啟動」取代的舊 session 不更新狀態
        guard TerminalRegistry.shared.existing(roleID) === self else { return }
        RoleStore.shared.setRuntime(roleID, .exited(code: exitCode))
        PartyCenter.shared.terminalExited(roleID)
    }
}

/// 持有所有角色的終端。切換角色時終端不會被銷毀，CLI 行程持續執行。
@MainActor
final class TerminalRegistry {
    static let shared = TerminalRegistry()

    private var sessions: [UUID: TerminalSession] = [:]
    private var timer: Timer?
    private var keyMonitor: Any?

    private init() {
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { TerminalRegistry.shared.refreshBusy() }
        }
        // Shift+Enter → 送出 ESC+CR（Claude Code 視為換行，不會送出訊息）。
        // SwiftTerm 的 keyDown 不能覆寫，所以在 App 層攔截；輸入法組字中不攔截。
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.keyCode == 36,
                  event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .shift,
                  let term = event.window?.firstResponder as? PartyTerminalView,
                  !term.hasMarkedText() else { return event }
            term.send(source: term, data: [0x1B, 0x0D][...])
            return nil
        }
    }

    func session(for id: UUID) -> TerminalSession {
        if let s = sessions[id] { return s }
        let s = TerminalSession(roleID: id)
        sessions[id] = s
        return s
    }

    func existing(_ id: UUID) -> TerminalSession? { sessions[id] }

    func remove(_ id: UUID) {
        guard let s = sessions.removeValue(forKey: id) else { return }
        s.terminate()
        s.view.removeFromSuperview()
    }

    func terminateAll() {
        for s in sessions.values { s.terminate() }
    }

    func noteOutput(_ id: UUID) {
        sessions[id]?.lastOutput = Date()
    }

    /// 沒有 hooks 的終端（codex，或 hooks server 起不來時）用「最近有輸出」判斷是否在工作。
    /// 使用者打字的回顯不算：輸出必須在最後一次輸入 0.5 秒之後。
    private func refreshBusy() {
        let store = RoleStore.shared
        let now = Date()
        for (id, s) in sessions where s.started && !s.exited && !s.hooksActive {
            let busy = now.timeIntervalSince(s.lastOutput) < 1.5
                && s.lastOutput.timeIntervalSince(s.lastInput) > 0.5
            let next = RuntimeState.running(busy ? .working : .idle)
            if store.state(id) != next { store.setRuntime(id, next) }
        }
        dumpScreensIfRequested()
    }

    // MARK: 開發用（只有設定 AGENTPARTY_SCREEN_DUMP=<資料夾> 才會啟用）
    // - 每 2 秒把各終端的文字寫到 <資料夾>/<roleID>.txt
    // - 若出現 <資料夾>/input-<roleID>.txt，就把內容當成鍵盤輸入送進該終端（之後送 Enter）
    // - 若出現 <資料夾>/xp-<roleID>.txt，就把該角色的經驗值設成檔案裡的數字（測試進化）
    // - 若出現 <資料夾>/drop-<roleID>.txt（每行一個檔案路徑），就當成把那些檔案拖進該終端（測試拖放，不送 Enter）
    // - hooks 事件會附加到 <資料夾>/hooks.log

    static let dumpDirectory = ProcessInfo.processInfo.environment["AGENTPARTY_SCREEN_DUMP"]
    private var dumpTick = 0

    private func dumpScreensIfRequested() {
        guard let dir = Self.dumpDirectory else { return }
        dumpTick += 1
        guard dumpTick % 4 == 0 else { return }
        DevTriggers.run(dir: dir)
        let store = RoleStore.shared
        for role in store.roles {
            let xpFile = "\(dir)/xp-\(role.id.uuidString).txt"
            guard let text = try? String(contentsOfFile: xpFile, encoding: .utf8),
                  let xp = Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { continue }
            try? FileManager.default.removeItem(atPath: xpFile)
            if let stage = store.setXP(role.id, xp) {
                StatusCenter.shared.announceEvolution(role, stage: stage)
            }
        }
        for (id, s) in sessions where s.started && !s.exited {
            let dropFile = "\(dir)/drop-\(id.uuidString).txt"
            if let text = try? String(contentsOfFile: dropFile, encoding: .utf8) {
                try? FileManager.default.removeItem(atPath: dropFile)
                let urls = text.split(separator: "\n").map { URL(fileURLWithPath: String($0)) }
                let pb = NSPasteboard(name: NSPasteboard.Name("AgentParty.drop-test"))
                pb.clearContents()
                pb.writeObjects(urls as [NSURL])
                s.view.acceptFiles(from: pb)
                pb.releaseGlobally()
            }
            let inputFile = "\(dir)/input-\(id.uuidString).txt"
            guard let text = try? String(contentsOfFile: inputFile, encoding: .utf8) else { continue }
            try? FileManager.default.removeItem(atPath: inputFile)
            let trimmed = text.trimmingCharacters(in: .newlines)
            if !trimmed.isEmpty { s.view.send(source: s.view, data: ArraySlice(Array(trimmed.utf8))) }
            // 分開送 Enter，避免被當成貼上內容裡的換行
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                s.view.send(source: s.view, data: [0x0D][...])
            }
        }
        for (id, s) in sessions where s.started {
            s.view.selectAll()
            let text = s.view.getSelection() ?? ""
            s.view.selectNone()
            let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
            let tail = lines.suffix(60).joined(separator: "\n")
            let role = RoleStore.shared.role(id)
            let name = role?.name ?? id.uuidString
            let evolving = RoleStore.shared.evolutions[id] != nil ? " · 進化中" : ""
            let stageText = role.map { " · \(Evolution.name(stage: $0.stage)) xp=\($0.xp)" } ?? ""
            let header = "# \(name) · \(RoleStore.shared.state(id).label)\(stageText)\(evolving) · \(Date())\n"
            try? (header + tail).write(toFile: "\(dir)/\(id.uuidString).txt", atomically: true, encoding: .utf8)
        }
    }
}
