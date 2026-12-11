import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 開發用：輸出怪獸圖鑑 PNG，方便檢查生成器的外觀（不開視窗）。
///
/// - `AgentParty --export-sheet <輸出.png> [--style cool] [名字1 名字2 …]`
///   每一列一個屬性，每個名字依序畫出 3 個進化階段。
/// - `AgentParty --export-catalog <輸出.png> [fire water …]`
///   帥氣風格的型錄：每一列一個屬性，三種體型 × 3 個進化階段，頭上部件依列輪替。
///   只列幾個屬性時會畫得比較大，方便看細節。
/// - `AgentParty --export-gallery <輸出.png> [--stage 3] 名字1 名字2 …`
///   帥氣風格的展示牆：每個名字一隻（屬性由名字決定），每列 8 隻。
enum SpriteSheetExporter {
    static func runIfRequested() {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--export-sheet"), index + 1 < args.count {
            let path = args[index + 1]
            var rest = Array(args.dropFirst(index + 2))
            var style = SpriteStyle.cute
            if let s = rest.firstIndex(of: "--style"), s + 1 < rest.count {
                style = SpriteStyle(rawValue: rest[s + 1]) ?? .cute
                rest.removeSubrange(s...(s + 1))
            }
            if rest.isEmpty { rest = ["前端工程師", "後端工程師", "QA 測試員"] }
            finish(exportSheet(to: path, names: rest, style: style), path)
        }
        if let index = args.firstIndex(of: "--export-gallery"), index + 1 < args.count {
            let path = args[index + 1]
            var rest = Array(args.dropFirst(index + 2))
            var stage = 3
            if let s = rest.firstIndex(of: "--stage"), s + 1 < rest.count {
                stage = Int(rest[s + 1]) ?? 3
                rest.removeSubrange(s...(s + 1))
            }
            let cells = rest.map { name -> Cell in
                let seed = SpriteGenerator.seed(for: name)
                let spec = SpriteSpec(seed: seed, element: SpriteGenerator.suggestedElement(seed: seed), style: .cool)
                return Cell(grid: SpriteGenerator.generate(spec, stage: stage), palette: spec.palette)
            }
            let rows = stride(from: 0, to: cells.count, by: 8).map { Array(cells[$0..<min($0 + 8, cells.count)]) }
            finish(draw(rows, groupSize: 8, to: path, pixel: 6), path)
        }
        if let index = args.firstIndex(of: "--export-catalog"), index + 1 < args.count {
            let path = args[index + 1]
            let only = args.dropFirst(index + 2).compactMap(Element.init(rawValue:))
            finish(exportCatalog(to: path, only: only), path)
        }
    }

    private static func finish(_ ok: Bool, _ path: String) -> Never {
        print(ok ? "已輸出 \(path)" : "輸出失敗")
        exit(ok ? 0 : 1)
    }

    /// 一格要畫的怪獸
    private struct Cell {
        let grid: SpriteGrid
        let palette: Element.Palette
    }

    static func exportSheet(to path: String, names: [String], style: SpriteStyle) -> Bool {
        let rows = Element.allCases.map { element in
            names.flatMap { name in
                (1...3).map { stage in
                    let spec = SpriteSpec(seed: SpriteGenerator.seed(for: name), element: element, style: style)
                    return Cell(grid: SpriteGenerator.generate(spec, stage: stage), palette: spec.palette)
                }
            }
        }
        return draw(rows, groupSize: 3, to: path)
    }

    static func exportCatalog(to path: String, only: [Element] = []) -> Bool {
        let rows = Element.allCases.enumerated().filter { only.isEmpty || only.contains($0.element) }.map { index, element in
            CoolGenome.Plan.allCases.flatMap { plan in
                (1...3).map { stage in
                    let genome = CoolGenome(plan: plan, headgear: index % 3, mane: true,
                                            tailSide: index % 2 == 0 ? .right : .left)
                    let inner = CoolSprites.paint(genome, element: element, stage: stage)
                    return Cell(grid: SpriteGenerator.outlined(inner), palette: element.palette(.cool))
                }
            }
        }
        return draw(rows, groupSize: 3, to: path, pixel: only.isEmpty ? 5 : 10)
    }

    /// 畫成格子：每格底部對齊、水平置中；每 groupSize 格之間多留一點間距
    private static func draw(_ rows: [[Cell]], groupSize: Int, to path: String, pixel: Int = 5) -> Bool {
        let cell = SpriteGenerator.canvasSize(stage: 3) + 2 + 2   // 最大的畫布 + 外框 + 間距
        let columns = rows.map(\.count).max() ?? 0
        let groups = max(1, (columns + groupSize - 1) / groupSize)
        let width = columns * cell * pixel + (groups - 1) * pixel * 4
        let height = rows.count * cell * pixel

        guard width > 0, height > 0, let ctx = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }

        ctx.setFillColor(CGColor(srgbRed: 0.16, green: 0.16, blue: 0.18, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        for (row, cells) in rows.enumerated() {
            for (col, item) in cells.enumerated() {
                let grid = item.grid
                let originX = col * cell * pixel + (col / groupSize) * pixel * 4 + (cell - grid.width) / 2 * pixel
                let originYTop = row * cell * pixel + (cell - 1 - grid.height) * pixel
                for y in 0..<grid.height {
                    for x in 0..<grid.width {
                        guard let hex = item.palette.hex(for: grid.cells[y][x]) else { continue }
                        ctx.setFillColor(CGColor(
                            srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                            green: CGFloat((hex >> 8) & 0xFF) / 255,
                            blue: CGFloat(hex & 0xFF) / 255,
                            alpha: 1
                        ))
                        // CGContext 原點在左下，所以 y 要翻轉
                        let top = originYTop + y * pixel
                        ctx.fill(CGRect(x: originX + x * pixel, y: height - top - pixel, width: pixel, height: pixel))
                    }
                }
            }
        }

        guard let image = ctx.makeImage(),
              let dest = CGImageDestinationCreateWithURL(
                URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil
              ) else { return false }
        CGImageDestinationAddImage(dest, image, nil)
        return CGImageDestinationFinalize(dest)
    }
}
