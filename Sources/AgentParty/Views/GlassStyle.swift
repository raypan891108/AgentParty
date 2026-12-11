import AppKit
import SwiftUI

/// 整個視窗共用的背景：參考 macOS 終端機的半透明深灰毛玻璃（會透出後面模糊的桌面）。
/// 側欄、角色資訊列、終端都畫在這一層上面，彼此只用細線分隔。
struct GlassBackdrop: View {
    var body: some View {
        let appearance = AppearanceSettings.shared
        ZStack {
            VisualEffect(material: .hudWindow)
            // 疊一層顏色（預設深灰，接近終端機的灰色玻璃）；顏色與濃度可在設定裡調
            appearance.tintColor.opacity(appearance.tintOpacity)
        }
        .animation(.easeOut(duration: 0.2), value: appearance.tintHex)
        .animation(.easeOut(duration: 0.2), value: appearance.tintOpacity)
    }
}

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material

    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        // 視窗不在前景時也保持毛玻璃，和終端機一樣
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = material
    }
}

/// 分隔用的細線
struct HairLine: View {
    enum Axis { case horizontal, vertical }
    var axis: Axis = .horizontal

    static let color = Color.white.opacity(0.14)

    var body: some View {
        switch axis {
        case .horizontal:
            Rectangle().fill(Self.color).frame(height: 1)
        case .vertical:
            Rectangle().fill(Self.color).frame(width: 1)
        }
    }
}

/// 設定視窗本身：透明背景（才看得到毛玻璃）、標題列透明、深色外觀
struct WindowConfigurator: NSViewRepresentable {
    final class Probe: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            window.isOpaque = false
            window.backgroundColor = .clear
            window.titlebarAppearsTransparent = true
            window.styleMask.insert(.fullSizeContentView)
            window.appearance = NSAppearance(named: .darkAqua)
        }
    }

    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ nsView: Probe, context: Context) {}
}
