import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// App 圖示產生器：輸出 1024×1024 PNG。
/// 設計：深灰漸層的 macOS 圓角方形 + 三隻原創像素怪獸組成的隊伍 + 像素風終端提示符號 `›_`。
/// 用法：`AgentParty --export-icon <輸出路徑.png>`
enum IconExporter {
    static func runIfRequested() {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--export-icon"), index + 1 < args.count else { return }
        let path = args[index + 1]
        let ok = export(to: path)
        print(ok ? "已輸出 \(path)" : "輸出失敗")
        exit(ok ? 0 : 1)
    }

    /// 隊伍成員：名字決定外型（與 App 內同一套生成器）
    struct Member {
        let name: String
        let element: Element
        let stage: Int
        let pixel: Int
        let centerX: Int
    }

    static let members: [Member] = [
        Member(name: "後端工程師", element: .water, stage: 2, pixel: 12, centerX: 282),
        Member(name: "QA測試員", element: .psychic, stage: 2, pixel: 12, centerX: 748),
        Member(name: "前端工程師", element: .fire, stage: 3, pixel: 16, centerX: 512),
    ]

    static func export(to path: String) -> Bool {
        let size = 1024
        guard let ctx = CGContext(
            data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        // 以左上角為原點畫圖比較直覺
        ctx.translateBy(x: 0, y: CGFloat(size))
        ctx.scaleBy(x: 1, y: -1)

        // 1. 圓角方形底（macOS 圖示格線：824×824，四周留 100）
        let tile = CGRect(x: 100, y: 100, width: 824, height: 824)
        let tilePath = CGPath(roundedRect: tile, cornerWidth: 185, cornerHeight: 185, transform: nil)
        ctx.saveGState()
        ctx.addPath(tilePath)
        ctx.clip()
        let gradient = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [rgb(0x3B3B47), rgb(0x24242C), rgb(0x16161C)] as CFArray,
            locations: [0, 0.55, 1]
        )!
        ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: tile.minY), end: CGPoint(x: 0, y: tile.maxY), options: [])

        // 上方柔和的玻璃反光（漸層，不留硬邊）
        let sheen = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.07),
                CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0),
            ] as CFArray,
            locations: [0, 1]
        )!
        ctx.drawLinearGradient(sheen, start: CGPoint(x: 0, y: tile.minY), end: CGPoint(x: 0, y: tile.minY + 420), options: [])

        // 主角背後的暖色光暈
        let glow = CGGradient(
            colorsSpace: CGColorSpace(name: CGColorSpace.sRGB),
            colors: [
                CGColor(srgbRed: 1.0, green: 0.62, blue: 0.3, alpha: 0.22),
                CGColor(srgbRed: 1.0, green: 0.62, blue: 0.3, alpha: 0),
            ] as CFArray,
            locations: [0, 1]
        )!
        ctx.drawRadialGradient(glow, startCenter: CGPoint(x: 512, y: 600), startRadius: 0,
                               endCenter: CGPoint(x: 512, y: 600), endRadius: 330, options: [])

        // 細細的掃描線，增加終端機的感覺
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.025))
        for y in stride(from: 100, to: 924, by: 12) {
            ctx.fill(CGRect(x: 100, y: y, width: 824, height: 4))
        }

        // 2. 左上角的像素風提示符號 ›_
        let prompt = [
            "X.......",
            ".X......",
            "..X.....",
            ".X......",
            "X...XXXX",
        ]
        drawPattern(prompt, in: ctx, originX: 176, originY: 176, pixel: 16, hex: 0x6EE7B7)

        // 3. 右上角的像素星星
        let star = [
            "..X..",
            "..X..",
            "XXXXX",
            "..X..",
            "..X..",
        ]
        drawPattern(star, in: ctx, originX: 752, originY: 196, pixel: 10, hex: 0xFFD166)
        drawPattern(star, in: ctx, originX: 812, originY: 300, pixel: 6, hex: 0xFFE680)
        drawPattern(star, in: ctx, originX: 690, originY: 300, pixel: 5, hex: 0x9BF0FF)

        // 4. 地面的影子
        let groundY = 830
        ctx.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.3))
        ctx.fillEllipse(in: CGRect(x: 150, y: groundY - 24, width: 724, height: 60))

        // 5. 三隻怪獸（兩側先畫，中間的蓋在上面）：以實際有畫的範圍置中、腳踩在地面上
        for m in members {
            let grid = SpriteGenerator.generate(seed: SpriteGenerator.seed(for: m.name), element: m.element, stage: m.stage)
            let rows = grid.cells.indices.filter { grid.cells[$0].contains { $0 != 0 } }
            let cols = (0..<grid.width).filter { x in grid.cells.contains { $0[x] != 0 } }
            guard let top = rows.first, let bottom = rows.last, let left = cols.first, let right = cols.last else { continue }
            let contentWidth = (right - left + 1) * m.pixel
            let x0 = m.centerX - contentWidth / 2 - left * m.pixel
            let y0 = groundY - (bottom + 1) * m.pixel
            _ = top
            for y in 0..<grid.height {
                for x in 0..<grid.width {
                    guard let hex = m.element.hex(for: grid.cells[y][x]) else { continue }
                    ctx.setFillColor(rgb(hex))
                    ctx.fill(CGRect(x: x0 + x * m.pixel, y: y0 + y * m.pixel, width: m.pixel, height: m.pixel))
                }
            }
        }
        ctx.restoreGState()

        // 6. 圓角方形的細邊框
        ctx.addPath(tilePath)
        ctx.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.14))
        ctx.setLineWidth(4)
        ctx.strokePath()

        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(
                URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil
              ) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }

    private static func drawPattern(_ rows: [String], in ctx: CGContext, originX: Int, originY: Int, pixel: Int, hex: UInt32) {
        ctx.setFillColor(rgb(hex))
        for (y, row) in rows.enumerated() {
            for (x, ch) in row.enumerated() where ch == "X" {
                ctx.fill(CGRect(x: originX + x * pixel, y: originY + y * pixel, width: pixel, height: pixel))
            }
        }
    }

    private static func rgb(_ hex: UInt32) -> CGColor {
        CGColor(
            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
