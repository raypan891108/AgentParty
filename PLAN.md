# AgentParty 計劃書

> 暫定名稱，隨時可改。撰寫日期：2026-11-16

一個 macOS 桌面 App。左側是「隊伍」側欄，每個成員是一個**角色**，各有一隻原創像素小怪獸。
點選角色後，右側就是它專屬的 **Claude Code 或 Codex 終端機**。

---

## 1. 目標與非目標

### 目標
- 左側側欄可以**新增、刪除、改名、排序**角色。
- 每個角色綁定一個 **claude** 或 **codex** CLI 終端，切換角色時終端**不中斷**。
- 每個角色有一隻**像素小怪獸**（類似寶可夢的風格，但完全原創），動作會反映 CLI 的狀態。
- 關掉 App 再打開時，角色和對話都能**接續**（resume）。

### 非目標（明確不做）
- ❌ 不呼叫 Anthropic 或 OpenAI 的 API，也不管理 API key。App 只是終端機外殼，裡面跑的是本機的 CLI，用的是 CLI 自己的訂閱登入。
- ❌ 不使用寶可夢官方圖或角色（有著作權），一律原創。
- ❌ v1 不做跨平台（只做 macOS），也不做雲端同步。
- ❌ v1 不做角色之間自動對話或分派任務，每個角色都由你自己操作。

---

## 2. 技術選型

沿用 ClaudePulse、ClaudeRanch 的慣例：

| 項目 | 選擇 | 理由 |
|---|---|---|
| UI | SwiftUI（macOS 14+） | 與既有專案一致 |
| 建置 | SwiftPM + Command Line Tools（`swift build`），不需要 Xcode | 同上 |
| 終端元件 | [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)（`LocalProcessTerminalView`） | 已處理 PTY、ANSI、resize；Deckard、omux 都用它 |
| 打包 | `scripts/make_app.sh` 產出 `build/AgentParty.app`（ad-hoc 簽名） | 沿用 ClaudeRanch 的腳本 |
| 狀態偵測 | Claude hooks（透過 `--settings` 只掛在 App 啟動的 session）加上 App 內建的 localhost HTTP server | 不改動全域 `~/.claude/settings.json` |
| 儲存 | `~/Library/Application Support/AgentParty/roles.json` | 純 JSON，方便除錯 |

---

## 3. 畫面配置

```
┌──────────────────────┬───────────────────────────────────────────┐
│ 🔥 前端工程師     ●   │  [像素怪獸大圖]  前端工程師                  │
│ 💧 後端工程師     ◐   │                 火屬性 · claude · 工作中    │
│ ⚡ QA 測試員      ○   │ ───────────────────────────────────────── │
│ 🔮 架構師         ○   │                                           │
│                      │   （SwiftTerm 終端：claude / codex）       │
│ ＋ 新增角色           │                                           │
└──────────────────────┴───────────────────────────────────────────┘
  ● 工作中   ◐ 等你回覆   ○ 閒置   ✕ 已結束
```
（側欄裡的 emoji 只是示意，實際上是像素圖。）

- 新增角色會開一張表單：名稱、claude 或 codex、工作資料夾、角色設定（提示詞）、模型、屬性（可選，預設隨機）。
- 側欄右鍵選單：改名、重新孵化（換一隻怪獸）、在 Finder 顯示工作資料夾、重新啟動終端、刪除。
- 快捷鍵：⌘1–⌘9 切換角色，⌘N 新增角色。

---

## 4. 資料模型

```swift
struct Role: Codable, Identifiable {
    var id: UUID
    var name: String              // 前端工程師
    var agent: Agent              // .claude / .codex
    var workdir: URL              // 這個角色的工作資料夾
    var prompt: String            // 角色設定，附加到 system prompt
    var model: String?            // 例如 opus / sonnet，nil 表示用 CLI 預設
    var permissionMode: String?   // 只有 claude 用
    var sessionId: UUID           // claude --session-id / --resume 用
    var sprite: SpriteSpec        // 怪獸外觀
    var xp: Int                   // 完成任務次數，用來升級和進化
    var order: Int
    var createdAt: Date
}

struct SpriteSpec: Codable {
    var seed: UInt32              // 名稱雜湊加上 salt，「重新孵化」就是 salt + 1
    var element: Element          // 火、草、水、電、超能、幽靈
    var customImage: String?      // 自訂 PNG 的檔名（Phase 4）
}
```

---

## 5. 終端與 CLI 啟動

### 5.1 啟動指令

一律透過登入 shell 啟動：`/bin/zsh -l -c 'exec <指令>'`。這樣可以拿到完整的 PATH，從 Finder 打開 .app 時才找得到 `~/.local/bin/claude`。

**Claude**（已在本機 `claude 2.1.310` 確認以下參數都存在）：

```sh
# 第一次（session 檔還不存在）
claude --session-id <uuid> -n "<角色名>" \
       --append-system-prompt "<角色設定>" \
       [--model <m>] [--permission-mode <p>] \
       --settings '<只給這個 session 的 hooks JSON>'

# 之後（session 檔已存在）
claude --resume <uuid> --append-system-prompt "<角色設定>" --settings '...'
```
- 判斷用 `--session-id` 還是 `--resume`：檢查 `~/.claude/projects/<編碼後的 workdir>/<uuid>.jsonl` 是否存在。
- 每次啟動都重新帶 `--append-system-prompt`，避免 resume 之後角色設定消失（待驗證）。

**Codex**（⚠️ 本機目前**沒有安裝 codex**，以下待驗證）：

```sh
codex [--profile <角色>] [-c notify='[...]'] "<角色設定>"   # 第一次
codex resume <id>                                          # 之後
```
- 角色設定當作第一句 prompt 傳入，或寫進 config.toml 的 profile。
- 需要研究 codex 的 session id 怎麼取得，才能對應回角色。

### 5.2 切換角色時保持終端存活（最重要的坑）

SwiftUI 用 `if` 或 `switch` 切換畫面時會**重建 view，子行程會被殺掉**。

做法：
- `TerminalRegistry` 持有 `[Role.ID: LocalProcessTerminalView]`。
- 右側用一個 `NSViewRepresentable` 容器，把所有終端都 `addSubview`，切換時只改 `isHidden`，並把焦點交給目前的終端（`makeFirstResponder`）。
- 在 view 有了實際尺寸之後才啟動行程，避免 PTY 一開始是 0×0。

### 5.3 行程結束
- 收到 `processTerminated` 時，角色狀態改成「已結束」，怪獸變灰。
- 終端上顯示「按 Enter 重新開啟」，重開時自動用 `--resume`。

---

## 6. 狀態偵測

```
claude（App 啟動的 session）
  └─ hooks 透過 --settings 注入，只影響這個 session
       └─ curl -s -m 2 --data-binary @- http://127.0.0.1:47824/hook/<roleId> || true
            └─ App 內建 HookServer（Network.framework，沿用 ClaudeRanch 的寫法）
                 └─ StatusStore → 側欄狀態燈和怪獸動畫
```

| Hook 事件 | 角色狀態 | 怪獸表現 |
|---|---|---|
| `UserPromptSubmit` / `PreToolUse` | 工作中 | 快速上下跳，泡泡顯示正在用的工具 |
| `Notification` | 等你回覆 | 慢跳，頭上冒「！」，加系統通知 |
| `Stop` | 完成 | 閃光 1.5 秒，**XP +1**，接著回到閒置 |
| `SessionEnd` / 行程結束 | 已結束 | 灰階、不動 |

- Port 用 **47824**（ClaudeRanch 用 47823，兩個 App 可以同時開）。
- 路徑直接帶 roleId，不需要再用 session_id 對應。
- Codex：用 config.toml 的 `notify`，在回合結束時呼叫 curl（待驗證）。

---

## 7. 像素怪獸系統

### 7.1 自動生成（2026-11-16 改版：收集型怪獸風格的原創生物）
- 風格參考收集型怪獸遊戲的可愛生物，但**造型全部原創**，不使用、不模仿任何既有角色。
- seed = `hash(名稱 + "#" + salt)` 決定「基因」：
  - 體型：圓球型、站立型、梨型（飄浮型只給幽靈）
  - 耳朵：無、尖耳、圓耳、長耳（電屬性只用圓耳或無，避免撞到知名角色的形象）
  - 眼睛：大眼加反光點，或細長眼；身體比例與眼距有些微變化；有沒有腳
- 屬性決定頭上的特徵（每階一個原創圖樣）：

| 屬性 | 主色 | 特徵 |
|---|---|---|
| 火 | 橘 | 頭上的火焰，越進化越大 |
| 草 | 綠 | 頭上的嫩芽（淺綠葉），第 3 階開出粉紅花 |
| 水 | 藍 | 頭鰭 |
| 電 | 黃 | 兩根發光觸角 |
| 超能 | 粉紅 | 額頭寶石，第 2 階起身邊有光球 |
| 幽靈 | 紫 | 飄浮身體、下襬發光，第 2 階起身邊有光球 |
| 暗 | 灰紫 | 刺刺的頭髮，第 2 階起額頭有金色新月 |

- 每格的值：0 空白、1 身體、2 陰影、3 深色（眼、嘴）、4 輪廓、5 肚子、6 特徵主色、7 特徵副色、8 白（反光）、9 發光的眼睛。
- 繪製：SwiftUI `Canvas` 一格一格畫，不開抗鋸齒。
- 檢查外觀：`.build/debug/AgentParty --export-sheet 圖鑑.png 名字1 名字2 …` 會輸出「7 屬性 × 每個名字 3 階」的圖鑑，不會開視窗。
  目前的圖鑑存成 [monster-sheet.png](monster-sheet.png)。

### 7.1b 帥氣風格（2026-11-16）
每個角色可以選「可愛」或「帥氣」（`SpriteSpec.style`；舊的 roles.json 沒有這個欄位，讀進來一律是可愛，外型不變）。
帥氣風格參考收集型怪獸遊戲裡「酷」系的角色（例如索羅雅克那種感覺），但**造型與配色全部原創**，不照抄任何既有角色。

- 程式在 `Sprites/CoolSprites.swift`。身體是手繪的左半邊模板（左右鏡像），三種體型 × 三個進化階段：

| 體型 | 外觀 | 頭上部件（由 seed 選一種） | 背後 |
|---|---|---|---|
| 獸人 | 直立的狐狼：尖耳、口鼻、獠牙、胸前的毛 | 高聳尖耳／外斜耳／耳尖簇毛 | 放射狀的大刺鬃毛、蓬鬆尾巴 |
| 龍 | 厚眉骨、鼻孔、獠牙、腹部鱗甲 | 後彎角／直角／頭冠 | 翅膀（第 2 階起）、箭頭尾巴 |
| 騎士 | 頭盔的發光眼縫、尖肩甲、胸甲徽記 | 羽飾／角／冠刃 | 深色披風加滾邊（第 2 階起） |

- 共通：眼睛會發光、斜向內側（眼神銳利）；光從左上來，身體右緣自動加陰影。
- seed 也決定：毛色（標準 50%、暗影 22%：炭黑身體配屬性色、銀白 28%）、獸人有沒有鬃毛（火與暗一定有）、尾巴在左或右、
  眼罩（獸人與龍：眼睛周圍一圈深色）或整條發光面甲（騎士）。
- 屬性特徵：火＝火焰鬃毛、水＝臉頰的鰭、草＝前臂的葉刃（第 2 階起）、電＝臉頰閃電紋、超能＝額頭寶石與光球、
  幽靈＝前臂以下化成發光的尖尾靈體與光球、暗＝額頭新月（第 2 階起）。
- 檢查外觀（都不開視窗）：
  - `--export-catalog 型錄.png [fire ghost …]`：三種體型 × 3 階 × 各屬性，只列幾個屬性時畫大一點。
  - `--export-gallery 展示.png [--stage N] 名字…`：每個名字一隻，看隨機生成的變化。範例：[cool-monsters.png](cool-monsters.png)。
  - `--export-sheet 圖鑑.png --style cool 名字…`：帥氣風格的進化線。範例：[cool-evolution.png](cool-evolution.png)。

### 7.2 動畫
| 狀態 | 動作 |
|---|---|
| 閒置 | 每 2 秒輕微呼吸（1px） |
| 工作中 | 每 350ms 跳一下 |
| 等你回覆 | 慢跳，頭上有「！」泡泡 |
| 完成 | 閃光 |
| 已結束 | 灰階 |

### 7.3 進化（Phase 4，✅ 2026-11-16）
| 型態 | 條件（完成次數） | 外觀 |
|---|---|---|
| 幼生 | 0–9 | 16×16 |
| 成長 | 10–49 | 20×20，特徵變大、嘴巴變成笑臉 |
| 覺醒 | 50+ | 24×24，眼睛變大，加上翅膀或角（由 seed 決定） |

- 每次 claude 完成一輪（Stop hook）XP +1，跨過門檻就進化。
- 進化動畫：新舊型態的白色剪影越閃越快（約 3 秒），最後變成新型態；同時發「進化了！」通知（取代該輪的完成通知）。
- 標題列顯示型態、進度條與「再 N 次進化」；編輯角色時可以看到三階的進化路線（還沒達到的顯示暗色）。

### 7.4 自訂圖案（Phase 4）
- 匯入 16×16 或 32×32 的 PNG，存到 `Application Support/AgentParty/sprites/<roleId>.png`。
- 推薦工具：Piskel（免費網頁版）、Aseprite。

---

## 8. 檔案結構

```
AgentParty/
├── PLAN.md                     ← 本文件
├── README.md                   （Phase 1 完成後補上）
├── Package.swift               （依賴 SwiftTerm）
├── scripts/
│   └── make_app.sh
└── Sources/AgentParty/
    ├── App/          AgentPartyApp.swift
    ├── Models/       Role.swift, RoleStore.swift
    ├── Terminal/     TerminalRegistry.swift, TerminalContainer.swift, SessionLauncher.swift
    ├── Sprites/      SpriteGenerator.swift, SpriteView.swift, Palette.swift
    ├── Status/       HookServer.swift, StatusStore.swift
    └── Views/        SidebarView.swift, RoleRow.swift, NewRoleSheet.swift, DetailHeader.swift
```

---

## 9. 里程碑

### Phase 0：技術驗證（約半天）
- [x] SwiftTerm 能用 `swift build` 編譯（不需要 Xcode）— SwiftTerm 1.99.3
- [x] .app 可以在 PTY 裡跑互動式 `claude`，**且已登入** — 獨立的 claude CLI 本來沒登入，改成注入訂閱 token（見 §12）
- [x] 在 SwiftTerm 裡**輸入中文**正常 — 2026-11-16 實測用中文對 claude 提問成功
- [ ] `--settings` 帶入的 hooks 真的會觸發（移到 Phase 3）
- [ ] 安裝 codex，確認 `resume` 和 `notify` 的用法 — 本機尚未安裝 codex

### Phase 1：MVP（1–2 天）
- [x] 側欄：新增、刪除、改名、拖曳排序
- [x] 每個角色一個 claude 或 codex 終端，切換時不中斷（TerminalRegistry + isHidden）
- [x] 自動生成像素怪獸（含簡易動畫：待命呼吸、有輸出時跳動）
- [x] ⌘1–⌘9 切換、⌘N 新增、⇧⌘R 重新啟動終端
- [x] 側欄固定貼在左邊（寬 260），沒有收合按鈕、也不能拖曳收起（改用 HStack，不用 NavigationSplitView）
- [x] 設定頁（⌘,）：貼上 Claude 訂閱 token、檢查登入狀態

**驗收**：開 3 個角色、各自對話，來回切換 10 次，對話都還在。（待人工測試）

### Phase 2：持久化（約 1 天）
- [x] `roles.json` 存取（讀取失敗會先備份，不會覆蓋）
- [x] 重開 App 時，claude 角色自動 `--resume`（待人工測試：要先送出一則訊息才會產生 session 檔）
- [x] 行程結束後顯示提示，可以「重新開啟」或「開新對話」
- [x] codex 角色的 resume：SessionStart hook 回報的 `session_id` 存在角色的 `codexSessionId`，重開時用 `codex resume <id>`（2026-11-16 實測：重開後接回原本的對話）

**驗收**：關掉 App 再打開，每個角色都接回原本的對話。

### Phase 3：狀態與動畫（1–2 天）✅ 2026-11-16
- [x] HookServer（127.0.0.1:47824 起跳）加上 `--settings` hooks — 實測 SessionStart → UserPromptSubmit → PreToolUse → PermissionRequest → PostToolUse → Stop 全部收到
- [x] 側欄狀態燈、怪獸動畫、「！」泡泡、完成閃光、Dock 徽章（等你回覆 + 完成未讀的數量）
- [x] 角色等你回覆或完成時發系統通知（點通知會跳到那個角色；同一角色只留最新一則）
- [x] 每完成一輪 XP +1（標題列顯示「完成 N 次」），Phase 4 的進化會用到
- [ ] 系統通知的點擊跳轉要在 .app 裡人工確認（`swift run` 沒有 bundle id，只能用 osascript 通知）

**驗收**：在背景角色裡觸發權限詢問時，側欄怪獸會冒「！」，並收到通知。（hooks 與狀態已實測；通知需人工確認）

### Phase 4：養成與進階（2–4 天，可挑著做）
- [x] XP、進化（三階、進化動畫、通知、進度條、進化路線預覽）
- [x] 怪獸改成收集型怪獸風格的原創生物（體型、耳朵、眼睛、屬性特徵）
- [ ] 匯入自訂 PNG
- [x] Codex 狀態：改用 codex hooks（不是 notify），用 `-c hooks.<事件>=[…]` 帶入，不覆寫使用者原本給 Computer Use 用的 `notify`
  - 已實測：codex 0.169.0 能讀懂這些參數；信任提示列出的正是這 8 個 hooks；信任後不再提示
  - 已實測（2026-11-16）：送出訊息後收到 SessionStart → UserPromptSubmit → Stop（含 `last_assistant_message`），狀態變「完成」、XP +1
  - 注意：codex 的 SessionStart 要等第一次送出訊息才觸發，不是一啟動就觸發
- [ ] 每個角色可選用獨立的 git worktree
- [ ] 側欄底部顯示 5h 額度（接 ClaudePulse 的用量模組）

---

## 10. 風險與對策

| 風險 | 影響 | 對策 |
|---|---|---|
| .app 找不到 `claude` 或 `codex` | 無法啟動 | 用 `zsh -l -c exec` 啟動；設定頁可以手動指定路徑 |
| 互動式 claude 顯示 Not logged in | 無法使用 | Phase 0 先驗證；備案是注入 `CLAUDE_CODE_OAUTH_TOKEN`（沿用 ClaudeRanch 的 Keychain） |
| 切換角色時行程被殺 | 對話中斷 | 用 TerminalRegistry 保留所有 NSView，只切換 isHidden |
| SwiftTerm 的中文輸入法有問題 | 很難輸入中文 | Phase 0 驗證；有問題就修 `NSTextInputClient` 或改用 libghostty |
| 多個角色改同一個資料夾 | 檔案互相覆蓋 | 預設每個角色用不同資料夾；Phase 4 加 worktree |
| 多個 Claude 角色共用 5h 額度 | 很快用完 | Phase 4 在側欄顯示額度 |
| 本機沒有 codex | Codex 角色無法使用 | 自行安裝（npm 或 Homebrew） |

---

## 11. 待決問題

1. **專案名稱**：暫定 AgentParty，有更好的名字隨時可以改。
2. **怪獸圖案**：純自動生成，還是自動生成加上可匯入 PNG？（預設兩者都要，匯入放在 Phase 4。）
3. **屬性**：隨機決定，還是建角色時自己選？（預設隨機，表單裡可以改。）
4. **與 ClaudeRanch 的關係**：先做成獨立 App；之後再考慮讓 ClaudeRanch 的桌面寵物直接顯示 AgentParty 的隊伍。
5. **一個角色要不要可以開多個分頁**（例如主終端加一個普通 shell）？v1 先一個角色一個終端。

---

## 12. 開發紀錄與發現（2026-11-16）

- **獨立的 claude CLI 在這台電腦上沒有登入**（`claude auth status` → `loggedIn: false`），桌面版 Claude 的憑證 CLI 用不到。
  解法和 ClaudeRanch 一樣：啟動 claude 時注入 `CLAUDE_CODE_OAUTH_TOKEN`（`claude setup-token` 產生的**訂閱** token）。
  讀取順序：App 環境變數 → 鑰匙圈 AgentParty → ClaudeRanch → ClaudePulse。
  實測 `authMethod: oauth_token`，走訂閱額度；claude 開頭會顯示「Claude API」，只是這種登入方式的標示。
- **工作資料夾在桌面／文件／下載底下時，macOS 會先跳隱私權對話框**。使用者按下之前 shell 會卡在 `getcwd`，畫面一片空白。
  已加上 5 秒後的提示文字。
- **ad-hoc 簽名每次重新編譯都會變**，所以「存取桌面」和「讀取鑰匙圈」的詢問可能在每次重新打包後再跳一次。
  之後可以考慮用固定的自簽憑證簽名。
- SwiftTerm 的 `keyDown` 不能覆寫，所以 Shift+Enter（送出 ESC+CR，在 claude 裡是換行）改在 App 層用 `NSEvent` 監聽處理。
- 「工作中」狀態暫時用「終端最近有輸出」判斷（排除自己打字的回顯），Phase 3 會改用 hooks。
- 開發用：設定環境變數 `AGENTPARTY_SCREEN_DUMP=<資料夾>` 啟動，每 2 秒會把各終端的文字和登入狀態寫進該資料夾。

### Phase 3 實測（claude 2.1.325）
- `claude --settings '<JSON>'` 帶入的 hooks 會和全域 `~/.claude/settings.json` 的 hooks **合併**，兩邊都會觸發，所以不用改全域設定。
- 這個版本有 `PermissionRequest` 事件，權限詢問出現時會觸發，是判斷「等你回覆」最準的訊號。
- `Notification` 的 payload 有 `notification_type`。閒置一分鐘後會送 `idle_prompt`（「Claude is waiting for your input」），不能當成等你回覆，已排除。
- `Stop` 的 payload 有 `last_assistant_message`，直接拿來當通知內容。
- 唯讀指令（例如 `date`）就算在 manual 模式也不會詢問權限，所以不會觸發「等你回覆」。
- 「完成」狀態：正在看那個角色時 2.5 秒後回到待命；在背景完成的會一直保留，直到你切過去看（也會清掉該角色的通知）。
- 外觀（2026-11-16）：整個視窗共用半透明深灰毛玻璃（參考 macOS 終端機），側欄、資訊列、終端用細線分隔；終端 `backgroundOpacity = 0`。
  背景顏色可在設定（⌘,）→ 外觀調整：調色盤、濃度滑桿、7 個深色預設配色，存在 UserDefaults，改了立刻生效。
  輸入法組字：SwiftTerm 內建的組字預覽是透明的，claude 自己畫的游標方塊會透上來壓住文字；
  PartyTerminalView 覆寫 setMarkedText／unmarkText／insertText，藏起 SwiftTerm 的預覽，改畫有深色底的組字框（CompositionView）。
  AgentParty 啟動的 claude 透過 `--settings` 改用 `dark-daltonized` 主題（全域若是淺色主題，例如 `light-daltonized`，訊息列底色在深色玻璃上太顯眼）；`--settings` 是否真的蓋過全域主題，待重開後目視確認。
- README 使用圖片（2026-12-11）：用假角色開示範版 App（另一個 bundle id、`AGENTPARTY_DATA_DIR` 指向示範資料）拍攝。
  App 自己用 `cacheDisplay` 把視窗存成 PNG（`Terminal/DevTriggers.swift`，`snapshot.txt` 觸發），不需要螢幕錄製權限。
  發現：新版 macOS 上 SwiftUI 的 List／ScrollView 內容和工具列的玻璃按鈕用這種方式拍不到，所以 `AGENTPARTY_DEMO=1`
  時側欄改用不捲動的排列、藏起工具列按鈕。毛玻璃背後的桌面也拍不到，改鋪外觀設定的深色底。
- 推上 GitHub 前的資安整理（2026-12-11）：掃描過要推的檔案，沒有金鑰、token、email、家目錄路徑，圖片沒有中繼資料。
  修正：HookServer 每個請求都檢查（沒有 Origin、Host 是 127.0.0.1／localhost、`X-AgentParty-Token` 正確），
  hooks 的 curl 改帶 `$AGENTPARTY_HOOK_TOKEN`（角色環境變數）。拿掉讀其他 App 鑰匙圈 token 的備援。README 加上安全性說明。
  注意：codex hooks 指令變了，信任紀錄的雜湊會不同，codex 會再問一次要不要信任 hooks。
- Claude 登入方式（2026-12-08）：遇到每個角色都顯示「OAuth token revoked · Please run /login」。原因是 App 注入的
  `CLAUDE_CODE_OAUTH_TOKEN`（11/19 setup-token 產生、存在 AgentParty 鑰匙圈）被撤銷，而它的優先順序高於 claude 自己的登入，
  所以在角色裡 /login 只救得了那一個、重啟又壞。修正：新增 `ClaudeAuthMode`（UserDefaults `claudeAuthMode`），
  預設 `cliLogin` 不注入 token，改用 claude 自己的登入（`claude auth login`，鑰匙圈、自動更新、所有角色共用）；
  「訂閱 token」仍可在設定切回。設定頁加入登入方式、`claude auth login` 登入視窗、登出。
  注意：claude 用 `USER` 環境變數找鑰匙圈裡的登入資料，SwiftTerm 的 getEnvironmentVariables 會帶 USER／LOGNAME。
- 網路用量（2026-11-20）：使用時發現每個 agent 很吃網路。查到 claude 原生版的自動更新每次下載約 340 MB（2.1.326→329 幾乎每天一版），
  而且每個 claude 行程各自下載（`~/.cache/claude/staging` 同一秒出現 9 份，對應 9 個 claude 角色），被中斷就白費、下次重來。
  `~/.claude.json` 的 `autoUpdates: false` 不會關掉它（`claude doctor` 顯示 enabled）。修正：baseEnvironment 加 `DISABLE_AUTOUPDATER=1`
  （`claude doctor` 確認變成 disabled）；設定 → 進階新增 CLI 版本與「更新…」（在小終端跑 `claude update`，只下載一次）。
- 設定整理與帳號（2026-11-19）：設定改成「帳號／外觀／進階」三個分頁，工具列的調色盤改成齒輪。
  - 帳號：Claude 用 `claude auth status`（帶著注入的 token）判斷狀態；「用瀏覽器登入」在設定裡開一個小終端跑 `claude setup-token`，
    從畫面抓出 `sk-ant-oat…`（CLI 在終端寬度處硬換行時，接上下一列）自動存進鑰匙圈。
    Codex 用 `codex login status`，email／方案從 `~/.codex/auth.json` 的 id_token 在本機解碼；登入跑 `codex login`，登出跑 `codex logout`。
  - 進階：交辦開關（UserDefaults `partyEnabled`，關掉時不帶 `--mcp-config`、工具呼叫也拒絕）、hooks 伺服器狀態、資料夾位置。
- 交辦機制 claude → claude（2026-11-17）：
  - `AgentParty --mcp-bridge` 是 stdio MCP 伺服器（`App/Launcher.swift` 在載入 SwiftUI 前就分流，不開視窗），
    claude 角色啟動時用 `--mcp-config` 掛上（和使用者原本的 MCP 合併）；工具呼叫用 HTTP 轉給 HookServer 的
    `POST /party/<roleID>/<工具>`，需帶 `X-AgentParty-Token`（每次啟動 App 隨機產生），網頁或其他程式不能冒用。
  - `Party/PartyCenter.swift`：交辦狀態 queued → delivered（打進終端）→ working（UserPromptSubmit）→ reporting（Stop，
    取 `last_assistant_message`）→ finished（回報已打進交辦人終端）。巢狀交辦用 parent 追蹤，子交辦沒回報前父交辦不算完成。
  - 送進終端：bracketed paste 包住內容、0.6 秒後再送 Enter；8 秒沒開始就補一次 Enter。App 自己送的輸入不算使用者打字。
  - `party_list`、`party_status` 透過 `--settings` 的 permissions.allow 免詢問；`party_delegate` 第一次會詢問。
  - codex（2026-11-19）：codex 角色用 `-c mcp_servers.agentparty.command/args/env=…` 掛上同一個橋接；
    codex 還沒送過訊息前沒有 hooks，送達條件改成「啟動超過 4 秒、畫面安靜」；codex 的 Interrupt 算交辦失敗。
    已用 `codex exec` + 模擬伺服器實測：codex 載入工具、呼叫 party_list／party_delegate、帶正確 token 與參數都正常。
    工具加上 MCP annotations（party_list／party_status 標 readOnlyHint）。
    2026-11-19 在 App 裡實測 claude 與 codex 互相交辦、回報成功。
  - 2026-11-19 事故：codex 啟動時的「Update available」畫面預設選 Update now，一個 Enter（可能是交辦送的）就跑
    `npm install -g`，因 /usr/local/lib/node_modules 屬於 root 而 EACCES、codex 結束。修正：codex 一律帶
    `-c check_for_update_on_startup=false`；交辦送達前檢查畫面最下面 16 列，有 Update now／Trust all and continue／
    Do you trust the files in this folder／Press enter to continue 就先不送。
- 拖放檔案與貼上圖片（2026-11-17）：SwiftTerm 的 Mac 終端本身不支援拖放，PartyTerminalView 自己註冊拖放類型。
  檔案 → 填入跳脫過的路徑（用 bracketed paste 包起來，claude 才會辨認成圖片）；圖片資料／檔案承諾 → 先存到
  `~/Library/Caches/AgentParty/Drops/` 再填路徑。覆寫 `paste(_:)`：Finder 複製的檔案填完整路徑，只有圖片時改送 Control+V（0x16），
  claude 與 codex 都會自己讀剪貼簿附加圖片。
- 帥氣風格怪獸（2026-11-16）：見 §7.1b。新角色預設帥氣，舊角色維持可愛，編輯角色時可切換。另外新增「暗」屬性（可愛與帥氣都有）。
- App 圖示（2026-11-16）：深灰漸層圓角方形 + 三隻原創像素怪獸（水・成長／火・覺醒／超能・成長）+ 像素風提示符號 `›_` 與星星。
  由 `IconExporter`（`--export-icon`）用同一套怪獸生成器畫出，原檔 `assets/AppIcon.png`，打包用 `assets/AppIcon.icns`。
- Codex（2026-11-16，codex-cli 0.169.0，用 `sudo npm install -g` 安裝在 /usr/local/bin，已用 ChatGPT 登入）：
  - hooks 事件：SessionStart、SessionEnd、UserPromptSubmit、PreToolUse、PostToolUse、PermissionRequest、Stop、Interrupt（沒有 Notification）。
  - 所有角色共用同一串 hook 指令，角色 ID 與 port 用環境變數 `$AGENTPARTY_ROLE_ID`、`$AGENTPARTY_HOOK_PORT` 傳入，
    所以信任只需要一次；事件名稱從 payload 的 `hook_event_name` 判斷。指令裡用 `$VAR` 而不是 `${VAR}`，因為 codex 會自己替換 `${…}`。
  - 信任紀錄寫在 `~/.codex/config.toml` 的 `[hooks.state."/<session-flags>/config.toml:<事件>:0:0"]`；要撤銷可在 codex 用 `/hooks` 管理。
  - 開發測試專用：`AGENTPARTY_CODEX_BYPASS_HOOK_TRUST=1` 會加上 `--dangerously-bypass-hook-trust`（只對該次啟動有效）。
- 開發用：`AGENTPARTY_DATA_DIR=<資料夾>` 可以用另一份 roles.json 測試；dump 模式下，寫入 `<dump>/input-<roleID>.txt` 會把內容當成鍵盤輸入送進終端，hooks 事件記錄在 `hooks.log`。

---

## 13. 參考專案

- [Deckard](https://github.com/gi11es/deckard)：Swift、AppKit、SwiftTerm，支援 Claude 和 Codex 的 resume，MIT（已封存）。**最主要的程式碼參考。**
- [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm)：終端元件
- [HiveTerm](https://trsdn.github.io/HiveTerm)：讓所有終端保持存活的切換做法
- [AgentsRoom](https://agentsroom.dev/)：概念最接近（有角色、頭像、側欄），閉源
- [Paseo](https://paseo.sh/)、[Emdash](https://www.morphllm.com/emdash-ai-coding-agent)、Conductor：多 agent 平行管理
