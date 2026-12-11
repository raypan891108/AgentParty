import AppKit

/// 開發用（只有設定 AGENTPARTY_SCREEN_DUMP=<資料夾> 才會啟用）：用檔案觸發的動作，拿來拍說明文件的截圖。
/// - `select.txt`：內容是角色名稱或 ID → 切到那個角色
/// - `editor.txt`：空白 → 打開「新增角色」；內容是角色名稱 → 編輯那個角色
/// - `snapshot.txt`：內容是檔名前綴 → 把 App 的每個視窗存成 `<資料夾>/shots/<前綴>-<n>.png`
@MainActor
enum DevTriggers {
    static func run(dir: String) {
        let store = RoleStore.shared
        if let text = take("\(dir)/select.txt"), let role = find(text) {
            store.selectedID = role.id
        }
        if let text = take("\(dir)/editor.txt") {
            store.editorTarget = find(text).map { .edit($0.id) } ?? .new
        }
        if let text = take("\(dir)/snapshot.txt") {
            let prefix = text.isEmpty ? "shot" : text
            let folder = URL(fileURLWithPath: dir).appendingPathComponent("shots", isDirectory: true)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var index = 0
            for window in NSApp.windows where window.isVisible && window.sheetParent == nil && window.frame.width > 300 {
                index += 1
                _ = WindowSnapshot.save(window, to: folder.appendingPathComponent("\(prefix)-\(index).png"), useLayers: false)
                _ = WindowSnapshot.save(window, to: folder.appendingPathComponent("\(prefix)-\(index)-layer.png"), useLayers: true)
            }
        }
    }

    /// 讀出檔案內容並刪掉檔案；沒有檔案回傳 nil
    private static func take(_ path: String) -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        try? FileManager.default.removeItem(atPath: path)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func find(_ text: String) -> Role? {
        guard !text.isEmpty else { return nil }
        let roles = RoleStore.shared.roles
        return roles.first { $0.name == text } ?? UUID(uuidString: text).flatMap { id in roles.first { $0.id == id } }
    }
}

/// 把 App 自己的視窗畫成 PNG（不需要螢幕錄製權限）。
/// 毛玻璃背後的桌面畫不出來，所以先鋪上和外觀設定相同的深色底；有打開的 sheet 會疊在上面。
@MainActor
enum WindowSnapshot {
    static func save(_ window: NSWindow, to url: URL, useLayers: Bool) -> Bool {
        let capture: (NSWindow) -> CGImage? = useLayers ? captureLayers : captureView
        guard let base = capture(window) else { return false }
        let scale = window.backingScaleFactor
        let width = Int(window.frame.width * scale), height = Int(window.frame.height * scale)
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        let full = CGRect(x: 0, y: 0, width: width, height: height)
        ctx.addPath(CGPath(roundedRect: full, cornerWidth: 12 * scale, cornerHeight: 12 * scale, transform: nil))
        ctx.clip()
        ctx.setFillColor(backgroundColor())
        ctx.fill(full)
        ctx.draw(base, in: full)

        if let sheet = window.attachedSheet, let image = capture(sheet) {
            // 背後變暗一點，像真的 sheet 一樣
            ctx.setFillColor(CGColor(gray: 0, alpha: 0.3))
            ctx.fill(full)
            let rect = CGRect(
                x: (sheet.frame.minX - window.frame.minX) * scale,
                y: (sheet.frame.minY - window.frame.minY) * scale,
                width: sheet.frame.width * scale,
                height: sheet.frame.height * scale
            )
            ctx.saveGState()
            ctx.addPath(CGPath(roundedRect: rect, cornerWidth: 10 * scale, cornerHeight: 10 * scale, transform: nil))
            ctx.clip()
            ctx.setFillColor(CGColor(srgbRed: 0.17, green: 0.17, blue: 0.18, alpha: 1))
            ctx.fill(rect)
            ctx.draw(image, in: rect)
            ctx.restoreGState()
        }

        guard let output = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(dest, output, nil)
        return CGImageDestinationFinalize(dest)
    }

    /// 用圖層畫：清單、表格這類 cacheDisplay 畫不出來的元件也畫得出來
    private static func captureLayers(_ window: NSWindow) -> CGImage? {
        guard let view = window.contentView?.superview ?? window.contentView, let layer = view.layer else { return nil }
        let scale = window.backingScaleFactor
        let width = Int(view.bounds.width * scale), height = Int(view.bounds.height * scale)
        guard let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.scaleBy(x: scale, y: scale)
        if layer.isGeometryFlipped {
            ctx.translateBy(x: 0, y: view.bounds.height)
            ctx.scaleBy(x: 1, y: -1)
        }
        layer.render(in: ctx)
        return ctx.makeImage()
    }

    /// 連同標題列（紅綠燈按鈕）一起畫
    private static func captureView(_ window: NSWindow) -> CGImage? {
        guard let view = window.contentView?.superview ?? window.contentView else { return nil }
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }

    /// 深灰底疊上外觀設定的顏色與濃度
    private static func backgroundColor() -> CGColor {
        let settings = AppearanceSettings.shared
        let hex = settings.tintHex, alpha = settings.tintOpacity
        func mix(_ shift: UInt32) -> CGFloat {
            let tint = CGFloat((hex >> shift) & 0xFF) / 255
            return 0.11 * (1 - alpha) + tint * alpha
        }
        return CGColor(srgbRed: mix(16), green: mix(8), blue: mix(0), alpha: 1)
    }
}
