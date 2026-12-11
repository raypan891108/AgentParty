import SwiftUI

/// 像素格的值
/// 0 空白、1 身體、2 陰影、3 深色（眼睛、嘴巴）、4 輪廓、5 肚子（淺色）、
/// 6 特徵主色、7 特徵副色、8 白色（眼睛反光）、9 發光的眼睛（帥氣風格）
struct SpriteGrid {
    let cells: [[UInt8]]
    var height: Int { cells.count }
    var width: Int { cells.first?.count ?? 0 }
}

/// 進化：依完成次數（XP）決定型態
enum Evolution {
    /// 每一階需要的完成次數
    static let thresholds = [0, 10, 50]
    static let names = ["幼生", "成長", "覺醒"]

    static func stage(xp: Int) -> Int {
        thresholds.lastIndex { xp >= $0 }.map { $0 + 1 } ?? 1
    }

    static func name(stage: Int) -> String {
        names[max(0, min(names.count - 1, stage - 1))]
    }

    /// 下一階需要的完成次數；已經是最終型態則為 nil
    static func nextThreshold(xp: Int) -> Int? {
        thresholds.first { $0 > xp }
    }

    /// 這一階的進度（0...1），最終型態為 1
    static func progress(xp: Int) -> Double {
        let s = stage(xp: xp)
        guard let next = nextThreshold(xp: xp) else { return 1 }
        let start = thresholds[s - 1]
        return Double(xp - start) / Double(next - start)
    }
}

/// 原創像素怪獸生成器（風格參考「收集型怪獸遊戲」的可愛生物，但造型全部原創）。
///
/// 外型由 seed 決定「基因」（體型、耳朵、眼睛、比例），屬性決定頭上的特徵；
/// 進化時畫布變大、特徵變華麗，第 3 階再加上翅膀或角，所以看得出是同一隻。
enum SpriteGenerator {
    /// FNV-1a（以 UTF-16 code unit 計算）
    static func hash(_ s: String) -> UInt32 {
        var x: UInt32 = 2_166_136_261
        for u in s.utf16 {
            x ^= UInt32(u)
            x = x &* 16_777_619
        }
        return x
    }

    static func seed(for name: String, salt: Int = 0) -> UInt32 {
        hash("\(name)#\(salt)")
    }

    static func suggestedElement(seed: UInt32) -> Element {
        var r = Mulberry32(state: seed ^ 0xA5A5_5A5A)
        let count = Element.allCases.count
        return Element.allCases[min(count - 1, Int(r.next() * Double(count)))]
    }

    /// 各階的畫布大小（不含外框）
    static func canvasSize(stage: Int) -> Int {
        switch stage {
        case ...1: return 16
        case 2: return 20
        default: return 24
        }
    }

    /// 補上陰影與外框（給直接用 CoolSprites 畫的型錄使用）
    static func outlined(_ inner: [[UInt8]]) -> SpriteGrid {
        SpriteGrid(cells: Painter.finish(inner))
    }

    static func generate(_ spec: SpriteSpec, stage: Int) -> SpriteGrid {
        generate(seed: spec.seed, element: spec.element, stage: stage, style: spec.style)
    }

    static func generate(seed: UInt32, element: Element, stage: Int = 1, style: SpriteStyle = .cute) -> SpriteGrid {
        if style == .cool {
            return SpriteGrid(cells: Painter.finish(CoolSprites.paint(seed: seed, element: element, stage: stage)))
        }
        let genome = Genome(seed: seed, element: element)
        var p = Painter(size: canvasSize(stage: stage))
        let anchors = p.drawBody(genome)
        p.drawFace(genome, anchors: anchors, stage: stage)
        p.drawFeature(element, anchors: anchors, stage: stage)
        if stage >= 3 { p.drawExtra(genome, anchors: anchors) }
        return SpriteGrid(cells: Painter.finish(p.c))
    }
}

// MARK: - 基因

private struct Genome {
    enum Plan { case round, biped, pear, floating }
    enum Ears { case none, pointy, round, long }
    enum Eyes { case big, tall }
    enum Extra { case wings, horns }

    let plan: Plan
    let ears: Ears
    let eyes: Eyes
    let extra: Extra
    let widthScale: Double
    let heightScale: Double
    let eyeGap: Double
    let hasFeet: Bool

    init(seed: UInt32, element: Element) {
        var r = Mulberry32(state: seed)
        var plan: Plan = [.round, .biped, .pear, .round, .biped, .floating][Int(r.next() * 6) % 6]
        var ears: Ears = [.none, .pointy, .round, .long][Int(r.next() * 4) % 4]
        let eyes: Eyes = r.next() < 0.7 ? .big : .tall
        let extra: Extra = r.next() < 0.5 ? .wings : .horns
        widthScale = 0.92 + r.next() * 0.16
        heightScale = 0.92 + r.next() * 0.16
        eyeGap = 0.11 + r.next() * 0.04
        hasFeet = r.next() < 0.8

        // 幽靈一定是飄浮型；飄浮型只給幽靈，其他屬性改成圓球型
        if element == .ghost {
            plan = .floating
        } else if plan == .floating {
            plan = .round
        }
        // 電屬性不用長耳或尖耳（黃色身體配尖耳容易和既有的知名角色撞形象），特徵交給觸角
        if element == .electric && (ears == .long || ears == .pointy) {
            ears = r.next() < 0.5 ? .round : .none
        }

        self.plan = plan
        self.ears = ears
        self.eyes = eyes
        self.extra = extra
    }
}

// MARK: - 繪製

private struct Anchors {
    /// 頭頂（中央那一欄最上面的身體格）
    var headTop: Int
    var eyeY: Int
    var bodyCenterY: Double
    var bodyRadiusX: Double
}

private struct Painter {
    let size: Int
    var c: [[UInt8]]

    init(size: Int) {
        self.size = size
        c = Array(repeating: Array(repeating: UInt8(0), count: size), count: size)
    }

    private var s: Double { Double(size) }
    private var mid: Double { s / 2 }

    // MARK: 基本筆刷

    mutating func set(_ x: Int, _ y: Int, _ v: UInt8, onlyEmpty: Bool = false) {
        guard x >= 0, x < size, y >= 0, y < size else { return }
        if onlyEmpty && c[y][x] != 0 { return }
        c[y][x] = v
    }

    /// 以畫布中線左右對稱的橢圓（cx 為左半邊的中心；cx == mid 時只畫一個）
    mutating func ellipse(cx: Double, cy: Double, rx: Double, ry: Double, _ v: UInt8,
                          onlyOn: UInt8? = nil, onlyEmpty: Bool = false) {
        let centers = cx == mid ? [cx] : [cx, s - cx]
        for center in centers {
            for y in 0..<size {
                for x in 0..<size {
                    let dx = (Double(x) + 0.5 - center) / rx
                    let dy = (Double(y) + 0.5 - cy) / ry
                    guard dx * dx + dy * dy <= 1 else { continue }
                    if let onlyOn, c[y][x] != onlyOn { continue }
                    set(x, y, v, onlyEmpty: onlyEmpty)
                }
            }
        }
    }

    /// 文字圖樣：. 略過、B 身體、S 陰影、E 深色、A 特徵主色、D 特徵副色、W 白色。
    /// 預設水平置中、最下面一列放在 bottomY，只畫進空白格（overwrite 時可覆蓋身體）
    mutating func stamp(_ rows: [String], bottomY: Int, centerX: Int? = nil, overwrite: Bool = false) {
        let width = rows.map(\.count).max() ?? 0
        let x0 = (centerX ?? size / 2) - width / 2
        for (i, row) in rows.enumerated() {
            let y = bottomY - (rows.count - 1 - i)
            for (j, ch) in row.enumerated() {
                let v: UInt8
                switch ch {
                case "B": v = 1
                case "S": v = 2
                case "E": v = 3
                case "A": v = 6
                case "D": v = 7
                case "W": v = 8
                default: continue
                }
                set(x0 + j, y, v, onlyEmpty: !overwrite)
            }
        }
    }

    // MARK: 身體

    mutating func drawBody(_ g: Genome) -> Anchors {
        let jw = g.widthScale, jh = g.heightScale
        var eyeY: Double
        var bodyCy: Double
        var bodyRx: Double

        // 耳朵先畫，頭會蓋在上面
        let headTopGuess: Double
        switch g.plan {
        case .round: headTopGuess = 0.6 * s - 0.31 * s * jh
        case .biped: headTopGuess = 0.37 * s - 0.24 * s * jh
        case .pear: headTopGuess = 0.4 * s - 0.21 * s * jh
        case .floating: headTopGuess = 0.5 * s - 0.3 * s * jh
        }
        drawEars(g, headTop: headTopGuess)

        switch g.plan {
        case .round:
            bodyCy = 0.6 * s; bodyRx = 0.36 * s * jw
            ellipse(cx: mid, cy: bodyCy, rx: bodyRx, ry: 0.31 * s * jh, 1)
            ellipse(cx: mid - 0.3 * s, cy: 0.66 * s, rx: 0.07 * s, ry: 0.09 * s, 1)
            eyeY = 0.52 * s
            ellipse(cx: mid, cy: 0.72 * s, rx: 0.19 * s, ry: 0.14 * s, 5, onlyOn: 1)
        case .biped:
            ellipse(cx: mid, cy: 0.37 * s, rx: 0.29 * s * jw, ry: 0.24 * s * jh, 1)
            bodyCy = 0.7 * s; bodyRx = 0.2 * s * jw
            ellipse(cx: mid, cy: bodyCy, rx: bodyRx, ry: 0.19 * s, 1)
            ellipse(cx: mid - 0.22 * s * jw, cy: 0.67 * s, rx: 0.06 * s, ry: 0.1 * s, 1)
            eyeY = 0.38 * s
            ellipse(cx: mid, cy: 0.73 * s, rx: 0.11 * s, ry: 0.12 * s, 5, onlyOn: 1)
        case .pear:
            ellipse(cx: mid, cy: 0.4 * s, rx: 0.24 * s * jw, ry: 0.21 * s * jh, 1)
            bodyCy = 0.68 * s; bodyRx = 0.33 * s * jw
            ellipse(cx: mid, cy: bodyCy, rx: bodyRx, ry: 0.24 * s, 1)
            eyeY = 0.41 * s
            ellipse(cx: mid, cy: 0.74 * s, rx: 0.19 * s, ry: 0.14 * s, 5, onlyOn: 1)
        case .floating:
            bodyCy = 0.5 * s; bodyRx = 0.33 * s * jw
            ellipse(cx: mid, cy: bodyCy, rx: bodyRx, ry: 0.3 * s * jh, 1)
            ellipse(cx: mid - 0.33 * s * jw, cy: 0.53 * s, rx: 0.06 * s, ry: 0.08 * s, 1)
            // 波浪狀的下襬
            let wisps: [Double] = size >= 20 ? [-0.24, -0.08, 0.08, 0.24] : [-0.18, 0, 0.18]
            for k in wisps where k <= 0 {
                ellipse(cx: mid + k * s, cy: 0.79 * s, rx: 0.075 * s, ry: 0.11 * s, 1)
            }
            eyeY = 0.46 * s
        }

        if g.hasFeet && g.plan != .floating {
            let footX = g.plan == .biped ? 0.11 : 0.16
            ellipse(cx: mid - footX * s, cy: 0.91 * s, rx: 0.08 * s, ry: 0.06 * s, 1)
        }

        let centerCol = size / 2
        var headTop = 2
        for y in 0..<size where c[y][centerCol] != 0 {
            headTop = y
            break
        }
        return Anchors(headTop: headTop, eyeY: Int(eyeY), bodyCenterY: bodyCy, bodyRadiusX: bodyRx)
    }

    private mutating func drawEars(_ g: Genome, headTop: Double) {
        switch g.ears {
        case .none:
            break
        case .pointy:
            // 三角形尖耳
            let height = max(3, Int(0.17 * s))
            let baseX = mid - 0.21 * s
            for i in 0..<height {
                let half = Double(height - i) * 0.5 * 0.13 * s / Double(height) + 0.5
                let y = Int(headTop) + 1 - i
                ellipse(cx: baseX + Double(i) * 0.012 * s, cy: Double(y) + 0.5, rx: half, ry: 0.5, 1)
            }
        case .round:
            ellipse(cx: mid - 0.21 * s, cy: headTop + 0.02 * s, rx: 0.09 * s, ry: 0.09 * s, 1)
            ellipse(cx: mid - 0.21 * s, cy: headTop + 0.02 * s, rx: 0.04 * s, ry: 0.04 * s, 5)
        case .long:
            ellipse(cx: mid - 0.13 * s, cy: headTop - 0.08 * s, rx: 0.055 * s, ry: 0.17 * s, 1)
            ellipse(cx: mid - 0.13 * s, cy: headTop - 0.06 * s, rx: 0.02 * s + 0.3, ry: 0.1 * s, 5)
        }
    }

    // MARK: 臉

    mutating func drawFace(_ g: Genome, anchors: Anchors, stage: Int) {
        let eyeSize = size >= 24 ? 3 : 2
        let leftEdge = Int((mid - g.eyeGap * s).rounded(.down)) - eyeSize + 1
        let top = anchors.eyeY - eyeSize + 1
        for (index, x0) in [leftEdge, size - leftEdge - eyeSize].enumerated() {
            switch g.eyes {
            case .big:
                for dy in 0..<eyeSize {
                    for dx in 0..<eyeSize { set(x0 + dx, top + dy, 3) }
                }
                // 反光點：兩眼都在左上角
                set(x0, top, 8)
                _ = index
            case .tall:
                let col = index == 0 ? x0 + eyeSize - 1 : x0
                for dy in 0..<eyeSize { set(col, top + dy, 3) }
                set(col, top + eyeSize, 3)
            }
        }
        // 小嘴巴
        let mouthY = anchors.eyeY + 2
        let center = size / 2
        set(center - 1, mouthY, 3)
        set(center, mouthY, 3)
        if stage >= 2 {
            set(center - 2, mouthY - 1, 3)
            set(center + 1, mouthY - 1, 3)
        }
    }

    // MARK: 屬性特徵

    mutating func drawFeature(_ element: Element, anchors: Anchors, stage: Int) {
        let top = anchors.headTop - 1
        switch element {
        case .fire:
            stamp(Self.fire[stage - 1], bottomY: top)
        case .grass:
            stamp(Self.grass[stage - 1], bottomY: top)
        case .water:
            stamp(Self.water[stage - 1], bottomY: top)
        case .electric:
            stamp(Self.electric[stage - 1], bottomY: top)
        case .psychic:
            // 額頭的寶石（覆蓋在頭上）
            stamp(Self.gem[stage - 1], bottomY: anchors.eyeY - (size >= 24 ? 3 : 2), overwrite: true)
            if stage >= 2 { drawOrbs(anchors: anchors, stage: stage) }
        case .ghost:
            // 下襬尾端發光
            for x in 0..<size {
                if let y = (0..<size).last(where: { c[$0][x] == 1 }), y > Int(anchors.bodyCenterY) + 2 {
                    set(x, y, 6)
                }
            }
            if stage >= 2 { drawOrbs(anchors: anchors, stage: stage) }
        case .dark:
            // 刺刺的頭髮，第 2 階起額頭有新月
            stamp(Self.darkTuft[stage - 1], bottomY: top)
            if stage >= 2 {
                stamp(Self.crescent, bottomY: anchors.eyeY - (size >= 24 ? 3 : 2), overwrite: true)
            }
        }
    }

    /// 身體兩側漂浮的小光球
    private mutating func drawOrbs(anchors: Anchors, stage: Int) {
        let y = anchors.headTop + 1
        let x = 1
        set(x, y, 6, onlyEmpty: true); set(x + 1, y, 6, onlyEmpty: true)
        set(x, y + 1, 7, onlyEmpty: true); set(x + 1, y + 1, 6, onlyEmpty: true)
        set(size - 1 - x, y, 6, onlyEmpty: true); set(size - 2 - x, y, 6, onlyEmpty: true)
        set(size - 1 - x, y + 1, 6, onlyEmpty: true); set(size - 2 - x, y + 1, 7, onlyEmpty: true)
    }

    // MARK: 第 3 階：翅膀或角

    mutating func drawExtra(_ g: Genome, anchors: Anchors) {
        switch g.extra {
        case .wings:
            let mid = Int(anchors.bodyCenterY) - 1
            var xl = 3
            for x in 0..<size where c[mid][x] != 0 {
                xl = x
                break
            }
            let shape: [(Int, Int)] = [
                (-1, 0), (-1, -1), (-2, -1), (-1, -2), (-2, -2), (-3, -2),
                (-2, -3), (-3, -3), (-4, -3), (-3, -4), (-4, -4), (-4, -5),
            ]
            for (dx, dy) in shape {
                let v: UInt8 = dy <= -4 ? 7 : 6
                set(xl + dx, mid + dy, v, onlyEmpty: true)
                set(size - 1 - (xl + dx), mid + dy, v, onlyEmpty: true)
            }
        case .horns:
            let top = anchors.headTop
            let x = size / 2 - 5
            let shape: [(Int, Int)] = [(0, 0), (0, -1), (-1, -1), (-1, -2), (-2, -3)]
            for (dx, dy) in shape {
                set(x + dx, top + dy, 6, onlyEmpty: true)
                set(size - 1 - (x + dx), top + dy, 6, onlyEmpty: true)
            }
        }
    }

    // MARK: 特徵圖樣（原創）

    static let fire: [[String]] = [
        [
            "..A.",
            ".AA.",
            "ADDA",
        ],
        [
            "...A..",
            "..AA..",
            ".AADA.",
            ".ADDA.",
            "AADDAA",
        ],
        [
            "..A...",
            "..AA.A",
            ".AAA.A",
            ".AADAA",
            "AADDDA",
            "ADDDDA",
            "AADDAA",
        ],
    ]

    // D = 淺綠色葉子、A = 粉紅花瓣、W = 花心
    static let grass: [[String]] = [
        [
            "DD.DD",
            ".DSD.",
            "..S..",
        ],
        [
            "DD...DD",
            "DDD.DDD",
            ".DDSDD.",
            "...S...",
        ],
        [
            "..AAA..",
            ".AAWAA.",
            "..AAA..",
            "DD.S.DD",
            "DDDSDDD",
            "...S...",
        ],
    ]

    static let water: [[String]] = [
        [
            ".A..",
            ".AA.",
            "AAAA",
        ],
        [
            "..A...",
            "..AA..",
            ".AADA.",
            "AAADAA",
        ],
        [
            "...A....",
            "...AA...",
            "..AADA..",
            ".AAADAA.",
            "AAAADAAA",
        ],
    ]

    static let electric: [[String]] = [
        [
            "A....A",
            ".S..S.",
        ],
        [
            "AA....AA",
            "AD....DA",
            "..S..S..",
            "...SS...",
        ],
        [
            ".AA....AA.",
            "ADDA..ADDA",
            ".AA....AA.",
            "..S....S..",
            "...S..S...",
        ],
    ]

    static let gem: [[String]] = [
        [
            "AA",
            "DD",
        ],
        [
            ".AA.",
            "ADDA",
            ".AA.",
        ],
        [
            ".AA.",
            "ADDA",
            "ADDA",
            ".AA.",
        ],
    ]

    static let darkTuft: [[String]] = [
        [
            "A.A.A",
            "AAAAA",
        ],
        [
            "A..A..A",
            "AA.A.AA",
            ".AAAAA.",
        ],
        [
            "A...A...A",
            "AA..A..AA",
            ".AA.A.AA.",
            "..AAAAA..",
        ],
    ]

    static let crescent = [
        ".DD",
        "D..",
        ".DD",
    ]

    // MARK: 陰影與外框

    static func finish(_ inner: [[UInt8]]) -> [[UInt8]] {
        let h = inner.count, w = inner[0].count
        var p = Array(repeating: Array(repeating: UInt8(0), count: w + 2), count: h + 2)
        for y in 0..<h {
            for x in 0..<w {
                var v = inner[y][x]
                if v == 1 && (y == h - 1 || inner[y + 1][x] == 0) { v = 2 }
                p[y + 1][x + 1] = v
            }
        }
        for y in 0..<(h + 2) {
            for x in 0..<(w + 2) where p[y][x] == 0 {
                let touches = [(0, 1), (1, 0), (0, -1), (-1, 0)].contains { dy, dx in
                    let yy = y + dy, xx = x + dx
                    guard yy >= 0, yy < h + 2, xx >= 0, xx < w + 2 else { return false }
                    let v = p[yy][xx]
                    return v != 0 && v != 4
                }
                if touches { p[y][x] = 4 }
            }
        }
        return p
    }
}

/// Mulberry32 亂數產生器
struct Mulberry32 {
    var state: UInt32

    mutating func next() -> Double {
        state = state &+ 0x6D2B_79F5
        var t = (state ^ (state >> 15)) &* (1 | state)
        t = (t &+ ((t ^ (t >> 7)) &* (61 | t))) ^ t
        return Double(t ^ (t >> 14)) / 4_294_967_296.0
    }
}

extension SpriteSpec {
    /// 這一隻的配色（帥氣風格的毛色由 seed 決定）
    var palette: Element.Palette {
        let tone = style == .cool ? CoolGenome(seed: seed, element: element).tone : 0
        return element.palette(style, tone: tone)
    }

    func color(for value: UInt8) -> Color {
        palette.hex(for: value).map { Color(hex: $0) } ?? .clear
    }

    var outlineColor: Color { Color(hex: palette.outline) }

    /// 標籤底色：可愛風格用身體色，帥氣風格（身體可能很暗或很淺）用特徵色
    var tintColor: Color {
        let p = palette
        return Color(hex: style == .cute ? p.body : p.accent)
    }
}

extension Element {
    var bodyColor: Color { Color(hex: palette(.cute).body) }
    var outlineColor: Color { Color(hex: palette(.cute).outline) }

    func color(for value: UInt8) -> Color {
        hex(for: value).map { Color(hex: $0) } ?? .clear
    }

    /// 0xRRGGBB，給 Canvas 與輸出圖鑑 PNG 共用
    func hex(for value: UInt8, style: SpriteStyle = .cute) -> UInt32? {
        palette(style).hex(for: value)
    }

    struct Palette {
        let body, shade, outline, light, accent, accent2, eye: UInt32
        /// 眼罩、嘴巴、鼻子
        var dark: UInt32 = 0x12121A

        func hex(for value: UInt8) -> UInt32? {
            switch value {
            case 1: return body
            case 2: return shade
            case 3: return dark
            case 4: return outline
            case 5: return light
            case 6: return accent
            case 7: return accent2
            case 8: return 0xFFFFFF
            case 9: return eye
            default: return nil
            }
        }
    }

    func palette(_ style: SpriteStyle, tone: Int = 0) -> Palette {
        switch style {
        case .cute:
            let (body, shade, outline, accent, accent2): (UInt32, UInt32, UInt32, UInt32, UInt32)
            switch self {
            case .fire: (body, shade, outline, accent, accent2) = (0xF59A4A, 0xC9632A, 0x3A1A0A, 0xFFD166, 0xEF4B3A)
            case .grass: (body, shade, outline, accent, accent2) = (0x7CC152, 0x4F8F2E, 0x1E3A12, 0xF49AC1, 0xC6F08A)
            case .water: (body, shade, outline, accent, accent2) = (0x5AA9E6, 0x2F6FB0, 0x0E2A4A, 0xD8F0FF, 0x8CC8F2)
            case .electric: (body, shade, outline, accent, accent2) = (0xF5D547, 0xC9A520, 0x4A3A06, 0x3B82F6, 0x9BF0FF)
            case .psychic: (body, shade, outline, accent, accent2) = (0xE07BB8, 0xA84685, 0x3E1430, 0xFFD34E, 0x7EE0FF)
            case .ghost: (body, shade, outline, accent, accent2) = (0x9B8FD9, 0x6A5DB0, 0x231C4A, 0x6EE7B7, 0xC9FFE8)
            case .dark: (body, shade, outline, accent, accent2) = (0x625E80, 0x45415F, 0x16131F, 0xB98CFF, 0xFFD34E)
            }
            return Palette(body: body, shade: shade, outline: outline, light: Self.mixWhite(body, 0.5),
                           accent: accent, accent2: accent2, eye: accent2, dark: 0x1C1C24)
        case .cool where tone == 1:
            // 暗影毛色：炭黑的身體，特徵與眼睛用屬性色
            switch self {
            case .fire:
                return Palette(body: 0x3D3236, shade: 0x281F23, outline: 0x0B0708, light: 0x9C8580,
                               accent: 0xFF6A2B, accent2: 0xFFD44A, eye: 0xFFD44A)
            case .grass:
                return Palette(body: 0x313A35, shade: 0x1F2622, outline: 0x070A08, light: 0x8FA394,
                               accent: 0x7BE05A, accent2: 0xE2FF9A, eye: 0xB6FF5A)
            case .water:
                return Palette(body: 0x2F3646, shade: 0x1E2330, outline: 0x06080D, light: 0x8494AE,
                               accent: 0x3FD0D9, accent2: 0xE6FCFF, eye: 0x7FF5FF)
            case .electric:
                return Palette(body: 0x37363F, shade: 0x24232B, outline: 0x08080B, light: 0x8E8C99,
                               accent: 0xFFD93B, accent2: 0xFFF6B0, eye: 0xFFE45C)
            case .psychic:
                return Palette(body: 0x3A3047, shade: 0x261E31, outline: 0x0A070D, light: 0x9688A8,
                               accent: 0xFF6FB5, accent2: 0xFFD34E, eye: 0xFF9BD8)
            case .ghost:
                return Palette(body: 0x2B2B33, shade: 0x1B1B22, outline: 0x060608, light: 0x6E6E80,
                               accent: 0xB78CFF, accent2: 0xEADCFF, eye: 0xB78CFF)
            case .dark:
                return Palette(body: 0x2E2A3A, shade: 0x1D1A26, outline: 0x060509, light: 0x6F6880,
                               accent: 0xE8B53A, accent2: 0xFFE7A0, eye: 0xB78CFF)
            }
        case .cool where tone == 2:
            // 銀白毛色：淺色的身體，特徵與眼睛用屬性色
            switch self {
            case .fire:
                return Palette(body: 0xEDE3D6, shade: 0xBFAF9C, outline: 0x3A1A10, light: 0xFFFFFF,
                               accent: 0xFF5A2B, accent2: 0xFFC23A, eye: 0xFF5A2B, dark: 0x3A1A10)
            case .grass:
                return Palette(body: 0xE6EED8, shade: 0xB3C2A0, outline: 0x1C2A14, light: 0xFFFFFF,
                               accent: 0x5DBB3A, accent2: 0xF49AC1, eye: 0x3FA83A, dark: 0x1C2A14)
            case .water:
                return Palette(body: 0xE4EEF5, shade: 0xAFC3D3, outline: 0x0E2236, light: 0xFFFFFF,
                               accent: 0x2F9BE0, accent2: 0x9FE6FF, eye: 0x2F9BE0, dark: 0x0E2236)
            case .electric:
                return Palette(body: 0xF2EFE4, shade: 0xC8C2AC, outline: 0x2A2610, light: 0xFFFFFF,
                               accent: 0xF5B800, accent2: 0x6FD7FF, eye: 0x2FA8FF, dark: 0x2A2610)
            case .psychic:
                return Palette(body: 0xF1E6F5, shade: 0xC8B2D4, outline: 0x2A1036, light: 0xFFFFFF,
                               accent: 0xB050E0, accent2: 0xFFD34E, eye: 0xB050E0, dark: 0x2A1036)
            case .ghost:
                return Palette(body: 0xE2E0F0, shade: 0xAEABC8, outline: 0x1A1830, light: 0xFFFFFF,
                               accent: 0x4FD6A0, accent2: 0xC9FFE8, eye: 0x2FBF8A, dark: 0x1A1830)
            case .dark:
                return Palette(body: 0xD9D9E0, shade: 0xA5A5B2, outline: 0x14141C, light: 0xFFFFFF,
                               accent: 0x6B4FD8, accent2: 0x2A2440, eye: 0x6B4FD8, dark: 0x14141C)
            }
        case .cool:
            // 帥氣風格：身體顏色較深、對比強，眼睛會發光
            switch self {
            case .fire:
                return Palette(body: 0xC2412D, shade: 0x86281B, outline: 0x2A0B06, light: 0xF6C28B,
                               accent: 0xFF9A2E, accent2: 0xFFE066, eye: 0xFFE066)
            case .grass:
                return Palette(body: 0x3F7F3B, shade: 0x285728, outline: 0x0D230E, light: 0xD9EBA3,
                               accent: 0x9BE05A, accent2: 0xF2FAA0, eye: 0xF2FF7A)
            case .water:
                return Palette(body: 0x2F6DA3, shade: 0x1E4A73, outline: 0x08192B, light: 0xBEE7F7,
                               accent: 0x3FD0D9, accent2: 0xE6FCFF, eye: 0x8AF6FF)
            case .electric:
                return Palette(body: 0x4C5672, shade: 0x333A52, outline: 0x0E111B, light: 0xC5CFE3,
                               accent: 0xFFD93B, accent2: 0xFFF6B0, eye: 0x7FE8FF)
            case .psychic:
                return Palette(body: 0x7446A0, shade: 0x4E2D70, outline: 0x1E0B2A, light: 0xEBCBF5,
                               accent: 0xFF6FB5, accent2: 0xFFD34E, eye: 0xFFC6EC)
            case .ghost:
                return Palette(body: 0x3D3A63, shade: 0x2A2847, outline: 0x08070F, light: 0x7C78B8,
                               accent: 0x6EE7B7, accent2: 0xC9FFE8, eye: 0x6EE7B7)
            case .dark:
                return Palette(body: 0x45475C, shade: 0x2F3142, outline: 0x0B0B12, light: 0x8C90A8,
                               accent: 0xA66BFF, accent2: 0xE3CCFF, eye: 0xFFC93C)
            }
        }
    }

    private static func mixWhite(_ hex: UInt32, _ amount: Double) -> UInt32 {
        func channel(_ shift: UInt32) -> UInt32 {
            let v = Double((hex >> shift) & 0xFF)
            return UInt32((v + (255 - v) * amount).rounded())
        }
        return (channel(16) << 16) | (channel(8) << 8) | channel(0)
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
