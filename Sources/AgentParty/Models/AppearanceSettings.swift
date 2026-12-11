import AppKit
import Observation
import SwiftUI

/// 背景外觀：毛玻璃上疊的顏色與濃度（存在 UserDefaults，改了立刻生效）
@MainActor
@Observable
final class AppearanceSettings {
    static let shared = AppearanceSettings()

    struct Preset: Identifiable {
        let name: String
        let hex: UInt32
        let opacity: Double
        var id: String { name }
    }

    /// 預設配色（都是深色，因為文字是白色）
    static let presets: [Preset] = [
        Preset(name: "終端機灰", hex: 0x262629, opacity: 0.45),
        Preset(name: "深夜藍", hex: 0x0F1B33, opacity: 0.55),
        Preset(name: "森林綠", hex: 0x0F2A1C, opacity: 0.55),
        Preset(name: "酒紅", hex: 0x2E0F1A, opacity: 0.55),
        Preset(name: "紫羅蘭", hex: 0x221636, opacity: 0.55),
        Preset(name: "可可", hex: 0x2B1E14, opacity: 0.55),
        Preset(name: "墨黑", hex: 0x000000, opacity: 0.6),
    ]

    private static let hexKey = "backgroundTintHex"
    private static let opacityKey = "backgroundTintOpacity"

    private(set) var tintHex: UInt32
    /// 顏色濃度（0 = 只有毛玻璃，1 = 完全不透明的純色）
    private(set) var tintOpacity: Double

    private init() {
        let defaults = UserDefaults.standard
        let first = Self.presets[0]
        tintHex = defaults.object(forKey: Self.hexKey).map { UInt32(truncatingIfNeeded: ($0 as? Int) ?? Int(first.hex)) } ?? first.hex
        tintOpacity = defaults.object(forKey: Self.opacityKey) as? Double ?? first.opacity
    }

    var tintColor: Color { Color(hex: tintHex) }

    func setTint(hex: UInt32) {
        tintHex = hex & 0xFFFFFF
        UserDefaults.standard.set(Int(tintHex), forKey: Self.hexKey)
    }

    func setOpacity(_ value: Double) {
        tintOpacity = max(0, min(1, value))
        UserDefaults.standard.set(tintOpacity, forKey: Self.opacityKey)
    }

    func apply(_ preset: Preset) {
        setTint(hex: preset.hex)
        setOpacity(preset.opacity)
    }

    func isCurrent(_ preset: Preset) -> Bool {
        tintHex == preset.hex && abs(tintOpacity - preset.opacity) < 0.005
    }

    /// 給 ColorPicker 用的雙向綁定
    var colorBinding: Binding<Color> {
        Binding(
            get: { self.tintColor },
            set: { newValue in
                guard let rgb = NSColor(newValue).usingColorSpace(.sRGB) else { return }
                let r = UInt32((rgb.redComponent * 255).rounded())
                let g = UInt32((rgb.greenComponent * 255).rounded())
                let b = UInt32((rgb.blueComponent * 255).rounded())
                self.setTint(hex: (r << 16) | (g << 8) | b)
            }
        )
    }

    var opacityBinding: Binding<Double> {
        Binding(get: { self.tintOpacity }, set: { self.setOpacity($0) })
    }
}
