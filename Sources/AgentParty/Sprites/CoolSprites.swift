import Foundation

/// 帥氣風格的原創怪獸：修長的體型、銳利發光的眼睛，加上鬃毛、角、尾巴、翅膀或披風。
/// 風格參考收集型怪獸遊戲裡「酷」系的角色，但造型全部原創，不模仿任何既有角色。
///
/// 做法：三種體型（獸人、龍、騎士）各有三個進化階段的手繪模板。模板只畫左半邊，再左右鏡像；
/// 接著依基因疊上耳朵或角、鬃毛、尾巴、翅膀、披風，最後依屬性加上特徵。
enum CoolSprites {
    static func paint(seed: UInt32, element: Element, stage: Int) -> [[UInt8]] {
        paint(CoolGenome(seed: seed, element: element), element: element, stage: stage)
    }

    static func paint(_ g: CoolGenome, element: Element, stage rawStage: Int) -> [[UInt8]] {
        let stage = max(1, min(3, rawStage))
        let base = CoolArt.base(g.plan, stage)
        var p = CoolPainter(size: SpriteGenerator.canvasSize(stage: stage))

        p.stamp(base.rows, mode: .overwrite)
        if element == .ghost { p.wraith(below: base.armRow) }
        if g.mask { g.plan == .knight ? p.visorBand(eyeRow: base.eyeRow) : p.mask(eyeRow: base.eyeRow) }
        p.marks(element, base: base, stage: stage)

        // 背後的部件：只畫進空白格，所以先畫的優先
        p.stamp(CoolArt.headgear(g.plan, variant: g.headgear, stage: stage))
        p.extras(element, base: base, stage: stage)
        if g.plan == .beast && g.mane {
            p.stamp(CoolArt.mane(stage: stage, flame: element == .fire))
        }
        switch g.plan {
        case .beast:
            if element != .ghost { p.stamp(CoolArt.beastTail[stage - 1], side: g.tailSide) }
        case .dragon:
            if element != .ghost { p.stamp(CoolArt.dragonTail[stage - 1], side: g.tailSide) }
            if stage >= 2 { p.stamp(CoolArt.wings[stage - 2]) }
        case .knight:
            // 幽靈騎士下半身是靈體，披風垂到地上會像兩條腿，所以不畫
            if stage >= 2 && element != .ghost { p.stamp(CoolArt.cape[stage - 2]) }
        }
        p.shadeRightEdges()
        return p.c
    }
}

// MARK: - 基因

struct CoolGenome {
    enum Plan: CaseIterable { case beast, dragon, knight }

    var plan: Plan
    /// 頭上的部件（0...2）：獸人＝耳朵樣式、龍＝角的樣式、騎士＝頭盔裝飾
    var headgear: Int
    /// 獸人才有鬃毛；火與暗屬性一定有
    var mane: Bool
    var tailSide: CoolPainter.Side
    /// 毛色：0 標準、1 暗影（炭黑身體配屬性色）、2 銀白
    var tone: Int
    /// 獸人、龍：眼睛周圍的深色眼罩；騎士：整條發光的面甲
    var mask: Bool

    init(plan: Plan, headgear: Int, mane: Bool, tailSide: CoolPainter.Side, tone: Int = 0, mask: Bool = false) {
        self.plan = plan
        self.headgear = headgear
        self.mane = mane
        self.tailSide = tailSide
        self.tone = tone
        self.mask = mask
    }

    init(seed: UInt32, element: Element) {
        var r = Mulberry32(state: seed ^ 0x5EED_C001)
        let x = r.next()
        plan = x < 0.45 ? .beast : (x < 0.75 ? .dragon : .knight)
        headgear = Int(r.next() * 3) % 3
        mane = r.next() < 0.6 || element == .fire || element == .dark
        tailSide = r.next() < 0.5 ? .left : .right
        let t = r.next()
        tone = t < 0.5 ? 0 : (t < 0.72 ? 1 : 2)
        mask = r.next() < 0.35
    }
}

// MARK: - 繪製

struct CoolPainter {
    enum Side { case both, left, right }
    enum Mode {
        case overwrite
        case onlyEmpty
        /// 只畫在身體（身體、陰影、淺色）上：花紋、寶石
        case onlyBody
    }

    let size: Int
    var c: [[UInt8]]

    init(size: Int) {
        self.size = size
        c = Array(repeating: Array(repeating: UInt8(0), count: size), count: size)
    }

    private var half: Int { size / 2 }

    static func value(_ ch: Character) -> UInt8? {
        switch ch {
        case "B": return 1
        case "S": return 2
        case "E": return 3
        case "O": return 4
        case "L": return 5
        case "A": return 6
        case "D": return 7
        case "W": return 8
        case "G": return 9
        default: return nil
        }
    }

    mutating func set(_ x: Int, _ y: Int, _ v: UInt8, _ mode: Mode) {
        guard x >= 0, x < size, y >= 0, y < size else { return }
        switch mode {
        case .overwrite: break
        case .onlyEmpty: if c[y][x] != 0 { return }
        case .onlyBody: if ![1, 2, 5].contains(c[y][x]) { return }
        }
        c[y][x] = v
    }

    /// 左半邊的圖樣：第 i 列畫在 top + i，第 j 欄畫在 dx + j，再鏡像到右半邊（side 只畫一邊時不鏡像）
    mutating func stamp(_ rows: [String], top: Int = 0, dx: Int = 0, side: Side = .both, mode: Mode = .onlyEmpty) {
        for (i, row) in rows.enumerated() {
            for (j, ch) in row.enumerated() {
                guard let v = Self.value(ch) else { continue }
                let x = dx + j
                if side != .right { set(x, top + i, v, mode) }
                if side != .left { set(size - 1 - x, top + i, v, mode) }
            }
        }
    }

    /// 置中的圖樣（不鏡像）：額頭的寶石、新月、閃電
    mutating func stampCenter(_ rows: [String], top: Int, mode: Mode = .onlyBody) {
        let width = rows.map(\.count).max() ?? 0
        let x0 = half - width / 2
        for (i, row) in rows.enumerated() {
            for (j, ch) in row.enumerated() {
                guard let v = Self.value(ch) else { continue }
                set(x0 + j, top + i, v, mode)
            }
        }
    }

    /// 某一列最左邊有畫東西的位置
    func leftEdge(_ y: Int) -> Int? {
        guard y >= 0, y < size else { return nil }
        return (0..<half).first { c[y][$0] != 0 }
    }

    /// 貼在身體外側的圖樣（左右鏡像）：圖樣的最右欄緊貼 anchorRow 那一列的身體左緣
    mutating func stampOutside(_ rows: [String], anchorRow: Int, top: Int) {
        guard let edge = leftEdge(anchorRow) else { return }
        let width = rows.map(\.count).max() ?? 0
        stamp(rows, top: top, dx: edge - width)
    }

    // MARK: 幽靈：前臂以下化成飄浮的靈體

    mutating func wraith(below cut: Int) {
        guard cut + 1 < size else { return }
        let row = c[cut]
        let isBody: (UInt8) -> Bool = { [1, 2, 5].contains($0) }
        // 那一列中央連續的軀幹寬度
        var left = half - 1
        while left > 0 && isBody(row[left - 1]) { left -= 1 }
        for y in (cut + 1)..<size {
            for x in 0..<size { c[y][x] = 0 }
        }
        let maxLen = size - 1 - cut
        let width = half - left
        for x in 0..<half where row[x] != 0 && row[x] != 4 {
            let len: Int
            if x >= left {
                // 軀幹：長短不一的尖尾，中間最長、外側次長
                let frac = Double(half - 1 - x) / Double(max(1, width))
                let ratio: Double = frac < 0.3 ? 1.0 : frac < 0.55 ? 0.4 : frac < 0.85 ? 0.75 : 0.25
                len = max(1, Int((Double(maxLen) * ratio).rounded()))
            } else {
                // 手臂：短短地淡出
                len = min(2, maxLen)
            }
            for k in 0..<len {
                // 尾端發光
                let v: UInt8 = k == len - 1 ? 6 : 1
                set(x, cut + 1 + k, v, .overwrite)
                set(size - 1 - x, cut + 1 + k, v, .overwrite)
            }
        }
    }

    /// 眼罩：眼睛那兩列，從臉的外緣內一格塗到眼睛內側再一格
    mutating func mask(eyeRow: Int) {
        for y in eyeRow...(eyeRow + 1) {
            guard let edge = leftEdge(y), let inner = (0..<half).last(where: { c[y][$0] == 9 }) else { continue }
            for x in (edge + 1)...min(half - 1, inner + 1) where c[y][x] == 1 || c[y][x] == 2 {
                c[y][x] = 3
                c[y][size - 1 - x] = 3
            }
        }
    }

    /// 騎士：兩道眼縫連成一整條發光的面甲
    mutating func visorBand(eyeRow: Int) {
        guard let first = (0..<half).first(where: { c[eyeRow][$0] == 9 }) else { return }
        for x in first..<half {
            c[eyeRow][x] = 9
            c[eyeRow][size - 1 - x] = 9
        }
    }

    // MARK: 屬性特徵

    /// 畫在身體上的花紋
    mutating func marks(_ element: Element, base: CoolBase, stage: Int) {
        switch element {
        case .psychic:
            // 額頭寶石
            let gem = CoolArt.gem[stage - 1]
            stampCenter(gem, top: base.eyeRow - gem.count)
        case .dark:
            // 額頭新月
            if stage >= 2 { stampCenter(CoolArt.crescent, top: base.eyeRow - 4) }
        case .electric:
            // 臉頰的閃電紋
            let y = base.eyeRow + 2
            if let e = leftEdge(y) {
                for (dx, dy) in [(1, 0), (2, 1), (1, 2)] {
                    set(e + dx, y + dy, 6, .onlyBody)
                    set(size - 1 - (e + dx), y + dy, 6, .onlyBody)
                }
            }
        default:
            break
        }
    }

    /// 長在身體外側的特徵（只畫進空白格）
    mutating func extras(_ element: Element, base: CoolBase, stage: Int) {
        switch element {
        case .water:
            // 臉頰兩側的鰭
            stampOutside(CoolArt.fin, anchorRow: base.eyeRow + 1, top: base.eyeRow - 1)
        case .grass:
            // 前臂的葉刃
            if stage >= 2 { stampOutside(CoolArt.blade, anchorRow: base.armRow, top: base.armRow - 3) }
        case .psychic, .ghost:
            // 漂浮的光球
            if stage >= 2 { stamp(CoolArt.orb, top: base.eyeRow - 4) }
        default:
            break
        }
    }

    /// 光從左上來：身體右緣加陰影，比較有立體感
    mutating func shadeRightEdges() {
        let original = c
        for y in 0..<size {
            for x in 0..<size where original[y][x] == 1 {
                if x == size - 1 || original[y][x + 1] == 0 { c[y][x] = 2 }
            }
        }
    }
}

// MARK: - 手繪圖樣（全部原創）

struct CoolBase {
    /// 左半邊（寬度 = 畫布的一半），右半邊鏡像
    let rows: [String]
    /// 眼睛最上面那一列
    let eyeRow: Int
    /// 前臂中段那一列（葉刃從這裡長出來）
    let armRow: Int
    /// 腰：幽靈從下一列開始變成飄浮的下襬
    let waist: Int
}

enum CoolArt {
    /// 前面補空白列，讓圖樣從第 top 列開始
    static func at(_ top: Int, _ rows: [String]) -> [String] {
        Array(repeating: "", count: top) + rows
    }

    static func base(_ plan: CoolGenome.Plan, _ stage: Int) -> CoolBase {
        switch plan {
        case .beast: return beast[stage - 1]
        case .dragon: return dragon[stage - 1]
        case .knight: return knight[stage - 1]
        }
    }

    // 字元：. 空白、B 身體、S 陰影、E 深色、O 輪廓線、L 淺色（口鼻、胸口、爪）、
    //       A 特徵主色、D 特徵副色、W 白色（獠牙）、G 發光的眼睛

    // MARK: 獸人型：直立的狐狼，尖耳、口鼻、胸前的毛

    static let beast: [CoolBase] = [
        CoolBase(rows: [
            "........",
            "........",
            "........",
            "........",
            "........",
            "......BB",
            "....BBBB",
            "...BBBBB",
            "..BBGGBB",
            "..BBBGLE",
            "..BBBLLL",
            "...BBWBB",
            "....BBLL",
            "...BBBLL",
            "...BBBBB",
            "....BB..",
        ], eyeRow: 8, armRow: 13, waist: 14),
        CoolBase(rows: [
            "..........",
            "..........",
            "..........",
            "..........",
            ".......BBB",
            ".....BBBBB",
            "....BBBBBB",
            "....BSSBBB",
            "...BBGGSBB",
            "...BBBGGLE",
            "..BBBBBLLL",
            "...BBBBWLE",
            "......BBLL",
            "...BBBBBLL",
            "..BBOBBBLL",
            "..BBOBBBBL",
            "..BB..BBBB",
            "..LL..BBBB",
            "......BBB.",
            ".....LBBL.",
        ], eyeRow: 8, armRow: 15, waist: 17),
        CoolBase(rows: [
            "............",
            "............",
            "............",
            "............",
            "............",
            "........BBBB",
            "......BBBBBB",
            ".....BBBBBBB",
            ".....BSSBBBB",
            "....BBGGSBBB",
            "....BBBGGBLE",
            "...BBBBBBLLL",
            "..BBBBBBLWLE",
            "....BBBBBLLL",
            "........BLLL",
            "....BBBBBLLL",
            "...BBBBBBBLL",
            "...BBOBBBBLL",
            "...BBOBBBBBL",
            "...BB..BBBBB",
            "...LL..BBBBB",
            ".......BBBB.",
            "........BB..",
            ".......LBBL.",
        ], eyeRow: 9, armRow: 18, waist: 20),
    ]

    // MARK: 龍型：粗壯的身體、厚重的眉骨、鼻孔與獠牙、腹部的鱗甲

    static let dragon: [CoolBase] = [
        CoolBase(rows: [
            "........",
            "........",
            "........",
            "........",
            "......BB",
            "....BBBB",
            "...BSSBB",
            "...BBGGB",
            "...BBBBB",
            "...BBBEB",
            "....WBBB",
            ".....BLL",
            "...BBBLL",
            "..BBBSSS",
            "...BBLLL",
            "...LBL..",
        ], eyeRow: 7, armRow: 13, waist: 14),
        CoolBase(rows: [
            "..........",
            "..........",
            "..........",
            "..........",
            "......BBBB",
            ".....BBBBB",
            "....SSSBBB",
            "....BGGSBB",
            "....BBBGBB",
            "...BBBBBBB",
            "...BBBBBEB",
            "....WBBBBB",
            "......BBLL",
            "...BBBBBLL",
            "..BBBBBBLL",
            "..BBBOBSSS",
            "..BBBOBLLL",
            "..LBL.BSSS",
            ".....BBBB.",
            "....LBLBL.",
        ], eyeRow: 7, armRow: 16, waist: 17),
        CoolBase(rows: [
            "............",
            "............",
            "............",
            "............",
            "........BBBB",
            "......BBBBBB",
            ".....BBBBBBB",
            ".....SSSBBBB",
            ".....BGGSBBB",
            ".....BBBGBBB",
            "....BBBBBBBB",
            "....BBBBBBEB",
            ".....WBBBBBB",
            "......BBBBBB",
            ".......BBBLL",
            "....BBBBBBLL",
            "..BBBBBBBLLL",
            "..BBBBOBBSSS",
            "..BBBBOBBLLL",
            "..BBBBOBBSSS",
            "..LBLB.BBLLL",
            "......BBBBB.",
            "......BBBBB.",
            ".....LBLBLB.",
        ], eyeRow: 8, armRow: 18, waist: 20),
    ]

    // MARK: 騎士型：頭盔的發光眼縫、肩甲、胸甲上的徽記

    static let knight: [CoolBase] = [
        CoolBase(rows: [
            "........",
            "........",
            "........",
            "........",
            "......BB",
            "....BBBB",
            "...BBBBB",
            "...SSSSS",
            "...EGGEB",
            "...BSSSB",
            "....BBBB",
            "..AAA.BB",
            "..AAAOLD",
            "...BBBLL",
            "...BBBBB",
            "....BB..",
        ], eyeRow: 8, armRow: 13, waist: 14),
        CoolBase(rows: [
            "..........",
            "..........",
            "..........",
            "......BBBB",
            ".....BBBBB",
            "....BBBBBB",
            "....BSSSSS",
            "....SEGGEB",
            "....BSSSSB",
            ".....BBSBB",
            "......BBBB",
            "..AAAA.BLL",
            "...AAAABLD",
            "...BB.BBDD",
            "...BB.BBLD",
            "...BB.SSSS",
            "...LL.BBBB",
            "......BBB.",
            "......LL..",
            ".....BBBB.",
        ], eyeRow: 7, armRow: 14, waist: 16),
        CoolBase(rows: [
            "............",
            "............",
            "............",
            "........BBBB",
            "......BBBBBB",
            ".....BBBBBBB",
            ".....BBBBBBB",
            ".....BSSSSSS",
            ".....SEGGGEB",
            ".....BSSSSSB",
            "......BBBBBB",
            "......BBSBSB",
            ".......BBBBB",
            "..AA....BBBB",
            "..AAAAA.BLLL",
            "...AAAAABLLL",
            "...BBB.BBLLD",
            "...BBB.BBLDD",
            "...BBB..BLLD",
            "...BBB..SSSS",
            "...LLL.BBBBB",
            ".......BBBB.",
            ".......LLL..",
            "......BBBB..",
        ], eyeRow: 8, armRow: 17, waist: 20),
    ]

    // MARK: 頭上的部件

    static func headgear(_ plan: CoolGenome.Plan, variant: Int, stage: Int) -> [String] {
        switch plan {
        case .beast: return ears[stage - 1][variant]
        case .dragon: return horns[stage - 1][variant]
        case .knight: return crests[stage - 1][variant]
        }
    }

    /// 獸人的耳朵：0 高聳尖耳、1 向外斜的耳朵、2 耳尖有簇毛
    static let ears: [[[String]]] = [
        [
            at(1, ["...B", "...BB", "...BLB", "....BLB", "....BBB"]),
            at(3, [".BB", "..BLB", "...BBB"]),
            at(1, ["...A", "...AB", "...BLB", "....BLB", "....BBB"]),
        ],
        [
            at(0, ["....B", "....BB", "....BLB", ".....BLB", ".....BBBB"]),
            at(2, [".BB", "..BBB", "..BLLBB", "...BBBB"]),
            at(0, ["....A", "....AB", "....BLB", ".....BLB", ".....BBBB"]),
        ],
        [
            at(0, [".....B", ".....BB", ".....BLB", "......BLB", "......BLLB", "......BBBBB"]),
            at(2, [".BB", "..BBB", "..BLLBB", "...BLLBBB", "....BBBB"]),
            at(0, [".....A", ".....AB", ".....BB", "......BLB", "......BLLB", "......BBBBB"]),
        ],
    ]

    /// 龍角：0 向後彎、1 直立、2 頭冠
    static let horns: [[[String]]] = [
        [
            at(1, ["..L", "...L", "...LLL"]),
            at(2, [".....L", ".....L"]),
            at(2, [".......A", "......AA"]),
        ],
        [
            at(0, ["..L", "...L", "...LL", "....LLL"]),
            at(1, ["......L", "......L", ".....LL"]),
            at(1, [".........A", "........AA", "......A.AA"]),
        ],
        [
            at(0, ["...L", "....L", "....LL", ".....LL", "......LLL"]),
            at(0, ["........L", "........L", ".......LL", ".......LL"]),
            at(0, ["...........A", "..........AA", ".......A..AA", ".......AA.AA"]),
        ],
    ]

    /// 騎士的頭盔裝飾：0 羽飾、1 角、2 冠刃
    static let crests: [[[String]]] = [
        [
            at(2, ["......D", ".....DDD"]),
            at(1, ["..L", "..L", "...L", "...LL"]),
            at(1, [".......A", "......AA", "......AA"]),
        ],
        [
            at(0, [".......D", "......DDD", ".......DDD"]),
            at(0, ["..L", "..L", "...L", "...LL", "....L"]),
            at(0, [".........A", "........AA", "........AA"]),
        ],
        [
            at(0, [".........D", "........DDD", ".........DDD"]),
            at(0, ["...L", "...L", "....L", "....LL", ".....LL"]),
            at(0, ["...........A", "..........AA", "..........AA"]),
        ],
    ]

    // MARK: 鬃毛（獸人）：火屬性會變成火焰鬃毛（D 是火焰的芯）

    static func mane(stage: Int, flame: Bool) -> [String] {
        let rows = manes[stage - 1]
        return flame ? rows : rows.map { $0.replacingOccurrences(of: "D", with: "A") }
    }

    /// 幾根分開、往外放射的大刺（中間留縫，外框會把它們分開），加上頭頂的瀏海
    static let manes: [[String]] = [
        at(3, [
            ".......A",
            ".A....AA",
            ".AA",
            "..A",
            "A",
            "AD",
        ]),
        at(2, [
            ".........A",
            ".A......AA",
            ".AA",
            "..ADA",
            "...A",
            "A",
            "AAD",
            ".AA",
            "",
            "AA",
            ".A",
        ]),
        at(2, [
            "...........A",
            ".A........AA",
            ".AA......AAA",
            "..AD",
            "..ADA",
            "...AA",
            "A",
            "AAD",
            ".AAA",
            "",
            ".A",
            "AAD",
            "A",
        ]),
    ]

    // MARK: 尾巴（只畫一邊）

    /// 獸人：蓬鬆的尾巴從腰後繞出來往上翹，尾尖是特徵色
    static let beastTail: [[String]] = [
        at(8, [
            "A",
            "AA",
            "BB",
            "BB",
            ".BB",
            ".BBB",
            "..BBB",
        ]),
        at(10, [
            "A",
            "AA",
            "AD",
            "BA",
            "BB",
            "BB",
            ".BB",
            ".BBB",
            "..BBBB",
        ]),
        at(12, [
            "A",
            "AA",
            "ADA",
            "BAA",
            "BBB",
            "BBB",
            ".BBB",
            ".BBBB",
            "..BBBBB",
            "...BBBB",
        ]),
    ]

    /// 龍：粗尾巴貼著地面繞到旁邊，尾端是箭頭狀
    static let dragonTail: [[String]] = [
        at(10, [
            ".A",
            "AAA",
            ".B",
            ".BB",
            "..BBB",
        ]),
        at(12, [
            ".A",
            "AAA",
            "ADA",
            ".B",
            ".BB",
            ".BBB",
            "..BBBB",
        ]),
        at(14, [
            "..A",
            ".AAA",
            "AADAA",
            "..B",
            "..BB",
            ".BBB",
            ".BBBB",
            "..BBBBB",
            "...BBBB",
        ]),
    ]

    /// 龍的翅膀（第 2、3 階）：A 是骨架、D 是翼膜
    static let wings: [[String]] = [
        at(3, [
            "A",
            "AA",
            "ADA",
            "ADDA",
            "ADDA",
            "ADDA",
            "AD.DA",
            "A...DA",
            "....DDA",
        ]),
        at(4, [
            "A",
            "AA",
            "ADA",
            "ADDA",
            "ADDDA",
            "ADDDA",
            "ADDDA",
            "ADDDDA",
            "AD.DDDA",
            "A...DDDA",
            ".....DDDA",
        ]),
    ]

    /// 騎士的披風（第 2、3 階）
    /// 深色布料（S）加特徵色滾邊（A）
    static let cape: [[String]] = [
        at(12, [
            ".A",
            ".AS",
            "ASS",
            "ASS",
            "ASS",
            "ASS",
            "A.S",
        ]),
        at(14, [
            ".A",
            ".AS",
            "ASS",
            "ASS",
            "ASS",
            "ASS",
            "ASS",
            "ASS",
            "A.S",
        ]),
    ]

    // MARK: 屬性特徵

    static let gem: [[String]] = [
        ["DD"],
        ["AA", "DD"],
        [".AA.", "ADDA", ".AA."],
    ]

    static let crescent = [
        ".DD",
        "D..",
        ".DD",
    ]

    /// 水：臉頰的鰭
    static let fin = [
        "A..",
        "AA.",
        "ADA",
        ".AA",
    ]

    /// 草：前臂的葉刃
    static let blade = [
        "A..",
        "DA.",
        ".DA",
        "..A",
    ]

    /// 超能、幽靈：漂浮的光球
    static let orb = [
        "AA",
        "AD",
    ]
}
