# AgentParty 👾

一個 macOS App：左邊是角色隊伍，每個角色都有一隻原創的像素小怪獸，
點下去右邊就是它專屬的 **claude** 或 **codex** 終端機。

- App 只是終端機的外殼，裡面跑的是你電腦上真正的 CLI，**不呼叫任何 API**。
- 切換角色時終端不會中斷，每個 CLI 都在背景繼續跑。
- 關掉 App 再打開，claude 角色會自動接續原本的對話（`--resume`）。

完整規劃見 [PLAN.md](PLAN.md)。

![主視窗：左邊是角色隊伍，右邊是選中角色的 claude 終端](docs/images/main-window.png)

<p align="center"><img src="docs/images/role-editor.png" width="70%" alt="編輯角色：選 CLI、工作資料夾、角色設定，以及可愛／帥氣兩種怪獸風格和進化路線"></p>

> 截圖用的是示範用的假角色。

## 快速開始

```sh
scripts/make_app.sh            # 打包成 build/AgentParty.app
open build/AgentParty.app
```

開發時也可以直接 `swift run`。

### 第一次打開時

1. **登入**：到「設定」（⌘,）→「帳號」。
   - Claude：預設用 **claude 自己的登入**（存在鑰匙圈、會自動更新，所有角色共用）。按「用瀏覽器登入…」，
     或在任一個 claude 角色輸入 `/login` 一次即可。用的是訂閱額度，不是 API key。
     也可以把「登入方式」改成「訂閱 token」：App 會執行 `claude setup-token` 取得 token 並交給所有角色，
     但這組 token 優先順序比 claude 自己的登入高，被撤銷時所有角色都會出錯，要回設定換一組。
   - Codex：按「用瀏覽器登入…」，App 會執行 `codex login`，用 ChatGPT 帳號登入。
2. **資料夾權限**：角色的工作資料夾在「桌面／文件／下載」底下時，macOS 會詢問一次，按「允許」。
   還沒按之前終端會是空白的。

## 操作

| 動作 | 方式 |
|---|---|
| 新增角色 | ⌘N，或側欄底部的「新增角色」 |
| 切換角色 | 點側欄，或 ⌘1–⌘9 |
| 編輯、重新孵化、刪除 | 在側欄的角色上按右鍵 |
| 重新啟動終端 | ⇧⌘R，或標題列的 ↻ |
| 在 claude 裡換行 | Shift+Enter（或 Option+Enter） |
| 給 agent 看圖片或檔案 | 從 Finder 把檔案拖進終端（會填入路徑），或複製圖片後按 ⌘V |
| 設定（帳號、外觀、進階） | 視窗左上角的齒輪，或 ⌘, |
| 調整順序 | 在側欄拖曳 |

## 設定（⌘,）

| 分頁 | 內容 |
|---|---|
| 帳號 | Claude：目前狀態、使用哪個 token、用瀏覽器登入或換帳號、貼上 token、清除。Codex：狀態、帳號 email 與方案、登入或換帳號、登出 |
| 外觀 | 背景顏色、濃度、預設配色 |
| 進階 | CLI 版本與「更新 Claude」、交辦開關、hooks 伺服器狀態、資料夾位置（可在 Finder 中打開） |

- 換帳號後，已經開著的終端要按 ⇧⌘R 重新啟動才會用新的帳號。
- **網路用量**：claude 原本會在背景自動下載新版（每次約 340 MB），而且每個 claude 各下載各的、互不共用，
  9 個角色同時啟動就是 9 份。AgentParty 啟動的 claude 一律關掉自動更新（`DISABLE_AUTOUPDATER=1`），
  需要新版時到「設定 → 進階 → Claude → 更新…」下載一次，所有角色共用。
- codex 的登入存在 `~/.codex`，和 Codex App 共用，換帳號或登出會一起影響。

## 交辦：隊友互相派工（claude、codex 都可以）

每個角色（claude 和 codex）都會自動掛上 AgentParty 的交辦工具（MCP），可以把工作交給隊伍裡的其他角色，
claude 和 codex 之間也能互相交辦。直接跟角色說就好，例如：「把 API 的部分交給後端工程師做」、
「寫完後交給 codex 審查員檢查」。

| 工具 | 用途 |
|---|---|
| `party_list` | 看有哪些隊友、在做什麼 |
| `party_delegate` | 把工作交給某個隊友（第一次使用時 claude／codex 可能會問你要不要允許） |
| `party_status` | 看交出去的、和別人交給自己的工作進度 |

流程：
1. A 呼叫 `party_delegate`，馬上拿到「已交給 B」，不用等，可以先結束這一輪。
2. B 待命、而且你 4 秒內沒在 B 的終端打字時，AgentParty 把「【AgentParty 交辦 #n｜來自 A】…」打進 B 的終端並送出。
   B 的終端還沒啟動或已經結束，會自動在背景啟動（接續原本的對話）。codex 剛啟動時沒有狀態回報，會等它啟動超過 4 秒、畫面安靜下來才送。
3. B 做完這一輪，AgentParty 把 B 的最後一則回覆包成「【AgentParty 回報 #n】…」，等 A 待命時送進 A 的終端，A 接著處理。
4. B 做到一半又交辦給 C 的話，B 會等 C 回報、處理完，才算完成 A 的交辦。

- 側欄和標題列會用紫色小字顯示「處理「A」的交辦 #n」或「等「B」回報 #n」。
- 限制：交辦鏈最多 3 層；每個角色最多 3 件交辦排隊；不能交辦給自己。codex 被中斷（Esc）時，會回報「沒有完成」。
- 可以在「設定 → 進階」關掉交辦。
- 回報超過 6000 字會另存到 `~/Library/Application Support/AgentParty/reports/`，只送前段與檔案路徑。
- 交辦紀錄只存在記憶體裡，關掉 App 就清空。
- 每個角色都會用到你的 Claude 訂閱額度。你正在某個角色的輸入框打字但還沒送出時，交辦會等你停手 4 秒才送，
  但如果你留著沒送出的草稿，交辦內容會接在草稿後面一起送出。

## 圖片與檔案

- **拖放**：從 Finder 把檔案拖進角色的終端，放開後會填入跳脫過的完整路徑（和 macOS 終端機一樣，可一次拖多個）。
  claude 看到圖片路徑會自動附加成圖片（顯示 `[Image #1]`）。
- 從照片 App、瀏覽器等拖進來的圖片沒有實體檔案，會先存到 `~/Library/Caches/AgentParty/Drops/`，再填入那個路徑。
- **⌘V**：剪貼簿是 Finder 複製的檔案 → 填入完整路徑；剪貼簿只有圖片（例如 ⌘⇧⌃4 截圖）→ 自動改送 Control+V，
  claude／codex 會自己讀剪貼簿附加圖片。其他情況照常貼上文字。

## 像素怪獸與狀態

- 收集型怪獸風格的**原創**生物，依名字自動生成，同一個名字永遠是同一隻。
- 兩種風格，編輯角色時切換（新角色預設帥氣，舊角色維持可愛）：
  - **可愛**：圓滾滾的小生物，體型、耳朵、眼睛由名字決定。
  - **帥氣**：獸人、龍、騎士三種體型，眼睛發光、眼神銳利，有鬃毛、角、尾巴、翅膀或披風；
    毛色有標準、暗影、銀白三種。範例見 [cool-monsters.png](cool-monsters.png)、[cool-evolution.png](cool-evolution.png)。
- 7 種屬性：火、草、水、電、超能、幽靈、暗，各有自己的特徵（例如火焰鬃毛、臉頰的鰭、額頭寶石、飄浮的靈體）。
- 不喜歡的話，右鍵「重新孵化」換一隻（只換外型，屬性與風格不變）。
- **進化**：claude 每完成一輪 +1 經驗值，完成 10 次進化成「成長」、50 次進化成「覺醒」，
  會播放進化動畫並發通知。標題列有進度條，編輯角色時可以看到完整的進化路線。
- 圖鑑範例見 [monster-sheet.png](monster-sheet.png)。

claude 角色的狀態來自 hooks（只掛在 AgentParty 啟動的 claude 上，不會改你的全域設定）：

| 狀態 | 燈號 | 怪獸 | 通知 |
|---|---|---|---|
| 待命 | 灰 | 慢慢呼吸 | — |
| 工作中 | 綠 | 快速跳動，側欄顯示正在用的工具 | — |
| 等你回覆 | 橘 | 大力跳，頭上冒「！」 | ✅（不在看那個角色時） |
| 完成 | 藍 | 旁邊閃光，切過去看了才回到待命 | ✅（不在看那個角色時） |
| 進化中 | — | 新舊型態的剪影交替閃爍約 3 秒 | ✅ |
| 已結束 | 紅 | 變灰 | — |

- Dock 圖示上的數字 = 等你回覆 + 完成但還沒看的角色數。
- 點通知會打開 App 並切到那個角色。
- codex 角色也用 hooks 回報狀態（透過啟動參數帶入，不會改到你原本給 Computer Use 用的 `notify`）。
  第一次開 Codex 角色時，codex 會問要不要信任 AgentParty 的 hooks，選「Trust all and continue」即可，之後不會再問。
  不信任的話，會退回用「終端有沒有輸出」判斷工作中或待命。
- codex 角色送出第一則訊息後會記下 session id，重開 App 時用 `codex resume` 接續原本的對話。
- AgentParty 啟動的 codex 不會跳「有新版」畫面（`-c check_for_update_on_startup=false`）。那個畫面預設選「Update now」，
  而 codex 是用 sudo 裝的，在 App 裡更新一定會因權限失敗。要更新請自己在終端執行 `sudo npm install -g @openai/codex`。

## 安全性

- **不呼叫任何 API**：App 只是終端外殼，跑的是你電腦上已登入的 claude／codex CLI。
- **本機伺服器**：狀態回報與交辦工具用的 HTTP 伺服器只綁 `127.0.0.1`（47824–47833），而且每個請求都要：
  沒有 `Origin`（擋網頁發出的跨站請求）、`Host` 是本機（擋 DNS rebinding）、帶著每次啟動隨機產生的通行碼。
  通行碼透過環境變數交給角色，不寫進任何設定檔。
- **交辦等於讓 agent 指揮 agent**：被交辦的角色會用它自己的權限模式執行。
  不要把設成 `bypassPermissions` 的角色和交辦一起用，否則其他角色也能透過它做任何事。
- **登入**：預設用 claude 自己的登入，App 不碰 token。改用「訂閱 token」時，token 會放在角色的環境變數裡，
  agent 執行的每個指令都讀得到。
- **通知**：完成通知會顯示 agent 的最後一句回覆，鎖定畫面上也看得到。
- **開發用功能**：`AGENTPARTY_SCREEN_DUMP` 會把終端畫面寫到硬碟，也能透過檔案送出按鍵，只在開發時設定，
  而且不要指向別人也能寫入的資料夾。

## 資料存放位置

| 內容 | 位置 |
|---|---|
| 角色設定 | `~/Library/Application Support/AgentParty/roles.json` |
| 對話紀錄 | 由 CLI 自己保存（`~/.claude/projects/`、`~/.codex/`） |
| 訂閱 token | macOS 鑰匙圈，服務名稱 `AgentParty` |

## 開發用

```sh
AGENTPARTY_SCREEN_DUMP=/tmp/ap-dump swift run
```

每 2 秒把各終端的畫面文字寫到 `/tmp/ap-dump/<角色id>.txt`，登入檢查結果寫到 `auth-status.txt`，
hooks 事件記錄在 `hooks.log`。寫入 `/tmp/ap-dump/input-<角色id>.txt` 會把內容當成鍵盤輸入送進該終端（再補一個 Enter）。

加上 `AGENTPARTY_DATA_DIR=<資料夾>` 可以用另一份 `roles.json` 測試，不會動到正式的角色。
dump 模式下寫入 `xp-<角色id>.txt`（內容是數字）可以直接設定經驗值，用來測試進化；
寫入 `drop-<角色id>.txt`（每行一個檔案路徑）等於把那些檔案拖進該終端，用來測試拖放。

拍說明文件的截圖：加上 `AGENTPARTY_DEMO=1`（不跳通知權限詢問，側欄改用拍得到的排列方式），再寫入
`select.txt`（角色名稱，切過去）、`editor.txt`（空白＝新增角色，或填角色名稱＝編輯）、`snapshot.txt`（檔名前綴），
App 會把自己的視窗存成 `<dump>/shots/<前綴>-<n>.png`，不需要螢幕錄製權限。

```sh
.build/debug/AgentParty --export-sheet 圖鑑.png 前端工程師 後端工程師   # 輸出怪獸圖鑑，不開視窗（加 --style cool 看帥氣風格）
.build/debug/AgentParty --export-gallery 展示.png 名字1 名字2 …          # 帥氣風格展示牆：每個名字一隻
.build/debug/AgentParty --export-catalog 型錄.png fire ghost           # 帥氣風格型錄：三種體型 × 3 階
.build/debug/AgentParty --export-icon assets/AppIcon.png               # 重新產生 App 圖示（1024×1024）
```

App 圖示改了之後，用 `sips` 產生各尺寸、`iconutil -c icns` 轉成 `assets/AppIcon.icns`，`scripts/make_app.sh` 會自動放進 .app。

## 授權

MIT，見 [LICENSE](LICENSE)。
