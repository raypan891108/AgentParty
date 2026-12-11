import SwiftUI

/// 進化動畫：從哪一階變過來、什麼時候開始
struct EvolutionAnimation: Equatable {
    let from: Int
    let start: Date
    static let duration: TimeInterval = 3.2
}

/// 畫出一隻像素怪獸。pixel = 一格像素的點數（建議整數，邊緣才會銳利）
///
/// | 狀態 | 動作 |
/// |---|---|
/// | 待命 | 慢慢呼吸 |
/// | 工作中 | 每格跳一下 |
/// | 等你回覆 | 大力跳，頭上冒「！」 |
/// | 完成 | 不動，旁邊閃光 |
/// | 未啟動／已結束 | 不動（已結束變灰） |
///
/// 進化中：新舊型態的白色剪影越閃越快，最後變成新型態。
struct SpriteView: View {
    let sprite: SpriteSpec
    var state: RuntimeState = .notStarted
    var pixel: CGFloat = 2
    var stage: Int = 1
    var evolution: EvolutionAnimation?

    private static let frame: TimeInterval = 0.35

    var body: some View {
        let sprite = self.sprite
        let palette = sprite.palette
        let current = SpriteGenerator.generate(sprite, stage: stage)
        let previous = evolution.map { SpriteGenerator.generate(sprite, stage: $0.from) }
        let state = self.state
        let pixel = self.pixel
        let evolution = self.evolution
        let boxW = max(current.width, previous?.width ?? 0)
        let boxH = max(current.height, previous?.height ?? 0)
        let animating = state.isRunning || evolution != nil

        TimelineView(.animation(minimumInterval: evolution == nil ? Self.frame : 0.05, paused: !animating)) { timeline in
            let now = timeline.date
            let tick = Int(now.timeIntervalSinceReferenceDate / Self.frame)
            let flicker = evolution.flatMap { Self.flicker(evolution: $0, now: now) }
            let grid = flicker == .old ? (previous ?? current) : current
            let dy = flicker == nil ? Self.bounce(state: state, tick: tick) : 0

            Canvas { ctx, _ in
                // 置中、腳對齊底部
                let ox = (boxW - grid.width) / 2
                let oy = boxH - grid.height
                for y in 0..<grid.height {
                    for x in 0..<grid.width {
                        let v = grid.cells[y][x]
                        guard v != 0 else { continue }
                        let color: Color = flicker == nil
                            ? Color(hex: palette.hex(for: v) ?? 0)
                            : (v == 4 ? Color(hex: palette.outline) : .white)
                        let rect = CGRect(
                            x: CGFloat(x + ox) * pixel,
                            y: CGFloat(y + oy + 2 - dy) * pixel,
                            width: pixel, height: pixel
                        )
                        ctx.fill(Path(rect), with: .color(color), style: FillStyle(antialiased: false))
                    }
                }
            }
            .overlay(alignment: .topTrailing) {
                if flicker == nil {
                    Self.badge(state: state, tick: tick, pixel: pixel)
                }
            }
            .overlay {
                if flicker != nil {
                    Image(systemName: "sparkles")
                        .font(.system(size: max(12, pixel * 6), weight: .bold))
                        .foregroundStyle(Color.yellow)
                        .opacity(tick % 2 == 0 ? 0.9 : 0.4)
                }
            }
        }
        // 高度多留 2 格：1 格給跳躍、1 格給大力跳
        .frame(width: pixel * CGFloat(boxW), height: pixel * CGFloat(boxH + 2))
        .saturation(isExited ? 0 : 1)
        .opacity(state.isRunning || evolution != nil ? 1 : 0.6)
        .accessibilityLabel("\(sprite.element.label)屬性、\(sprite.style.label)風格的像素怪獸，\(Evolution.name(stage: stage))型態，\(state.label)")
    }

    private var isExited: Bool {
        if case .exited = state { return true }
        return false
    }

    private enum Flicker { case old, new }

    /// 進化中回傳要畫哪一個剪影；結束後回傳 nil（正常顯示新型態）
    private static func flicker(evolution: EvolutionAnimation, now: Date) -> Flicker? {
        let t = now.timeIntervalSince(evolution.start)
        guard t >= 0, t < EvolutionAnimation.duration else { return nil }
        // 頻率隨時間加快：從每秒約 1.5 次到 8 次
        let phase = 1.5 * t + 1.1 * t * t
        return Int(phase * 2) % 2 == 0 ? .old : .new
    }

    private static func bounce(state: RuntimeState, tick: Int) -> Int {
        switch state {
        case .running(.working): return tick % 2
        case .running(.waiting): return [0, 1, 2, 1][tick % 4]
        case .running(.idle): return tick % 6 < 3 ? 0 : 1
        default: return 0
        }
    }

    @ViewBuilder
    private static func badge(state: RuntimeState, tick: Int, pixel: CGFloat) -> some View {
        let size = max(11, pixel * 5)
        switch state {
        case .running(.waiting):
            Text("!")
                .font(.system(size: size * 0.75, weight: .black, design: .rounded))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .background(Circle().fill(Color.orange))
                .scaleEffect(tick % 2 == 0 ? 1 : 0.85)
                .offset(x: size * 0.3, y: -size * 0.2)
        case .running(.done):
            Image(systemName: "sparkles")
                .font(.system(size: size * 0.9, weight: .bold))
                .foregroundStyle(Color.yellow)
                .opacity(tick % 3 == 0 ? 0.35 : 1)
                .offset(x: size * 0.3, y: -size * 0.2)
        default:
            EmptyView()
        }
    }
}
