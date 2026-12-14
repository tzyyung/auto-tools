# 研究紀錄：TeamViewer 剪貼簿卡死與事件偵測

開發過程的紀錄，依時間順序。前半段的 `experiments/` 是原型程式，**沒有放進 repo**，
結論已經併進正式版（`Sources/`）和測試（`Tests/`）。後面發現有錯的結論，會標「更正」。

## 問題與根本原因

- 現象：Mac 上開著多個 TeamViewer 連線、打開剪貼簿同步時，複製東西後整個 TeamViewer 偶爾會卡死，
  只能強制結束，所有連線一起斷掉。
- 從當機報告（`/Library/Logs/DiagnosticReports/TeamViewer_*.hang`）看出來的順序：
  1. TeamViewer 收到 PC 傳來的內容時，**先在 Mac 剪貼簿放一個「佔位」**（加上自己的標記
     `com.teamviewer.TVClipboard`），等真的有人要貼的時候，才由它自己提供資料。
  2. 之後 TeamViewer 的背景執行緒去讀剪貼簿，讀到的是自己的佔位，系統轉回來叫它自己交資料，
     交資料又要等那條背景執行緒 → 自己等自己，卡住（`psynch_cvwait`）。
  3. 這時候關閉連線視窗，主執行緒會等那條卡住的執行緒，整個程式就停了。
- 修正方式：佔位一出現，**由另一個程式（clipguard）先把每種格式讀一次**。系統會把資料存起來，
  之後誰再讀（包括 TeamViewer 自己），都直接拿存好的，不會再叫 TeamViewer 交資料。
- 檔案防不了：檔案要等在 Finder 貼上時才傳，佔位指向的是一個 0 bytes 的暫存檔。

# 剪貼簿變動：用事件偵測，不用定時檢查

macOS 沒有公開的剪貼簿變動通知（Apple 文件、Chromium 原始碼註解、Hammerspoon 文件都這樣寫）。
大多數工具（Maccy、Hammerspoon、GTK、Java）是每 0.1～1 秒查一次 `NSPasteboard.changeCount`。
以下兩種做法改用系統內部的「快取失效」訊號，變動當下就會收到通知。兩種都**用到沒公開的內部機制**，
macOS 改版時可能失效，所以要保留慢速定時檢查當備案。

## 背景：系統是怎麼通知的

剪貼簿服務 `pboard`（`/usr/libexec/pboard`，Mach 服務名稱 `com.apple.pasteboard.1`）
在剪貼簿被改寫時，會用 XPC 訊息 `com.apple.pboard.invalidate-cache`
通知「快取已經過期」的 App。App 這邊由 CoreFoundation 的 `__CFPasteboardHandleMessageFromDaemon`
處理，最後呼叫私有類別 `_CFPasteboardCache` 的 `-setChangeCount:`（值為 -1）。

**要重新登記**：pboard 只會通知「快取還有效」的 App。收到一次通知後，要再讀一次
`NSPasteboard.general.changeCount`，pboard 才會再把這個 App 當成需要通知的對象。

## 做法 1：攔截 `_CFPasteboardCache -setChangeCount:`（Chromium 的做法，主要採用）

- 來源：Chromium `base/mac/pasteboard_changed_observation.mm`（146.0.7680.75）
  https://chromium.googlesource.com/chromium/src/+/146.0.7680.75/base/mac/pasteboard_changed_observation.mm
- 在**自己的程式裡**把 `_CFPasteboardCache` 的 `setChangeCount:` 換成自己的實作：
  1. 通知「剪貼簿變了」
  2. 回到主執行緒讀一次 `NSPasteboard.general.changeCount`（重新登記）
  3. 呼叫原本的實作
- 防呆：先確認型別編碼是 `v20@0:8i16`，不符就不攔截（代表 macOS 內部改了）。
- 不需要動 TeamViewer，也不需要關閉 SIP。Chromium 已向 Apple 提需求（FB18125171）。
- 本機確認（2026-12-13，macOS 27.2）：類別與方法都存在，型別編碼 = `v20@0:8i16`。

## 做法 2：直接訂閱 pboard 的 XPC 通知（Deck 的做法，備用）

- 來源：Deck「Event-Driven Clipboard Monitoring on macOS」（2026-12-05）
  https://deckclip.app/newsroom/clipboard-monitoring
- `xpc_connection_create_mach_service("com.apple.pasteboard.1")`，依序送出：
  1. `com.apple.pboard.create`（對 "Apple CFPasteboard general"，取得 UUID、generation、計數）
  2. `com.apple.pboard.get-counts`（加入會收到失效通知的名單）
  3. `com.apple.pboard.refresh-cache`，並帶 `com.apple.pboard.includeAvailableData = false`
- 之後會非同步收到 `invalidate-entries`、`invalidate-cache` 或 `flush-entries`，收到後要重新訂閱。
- XPC 只當「門鈴」用，內容還是透過公開的 `NSPasteboard` 讀取。
- Deck 的備案：收不到事件時改回定時檢查（0.5～15 秒，視情況調整），連續漏掉 3 次就降級。
- 已知問題：睡眠醒來後 refresh-cache 可能回錯誤 -22，需要重新連線；需要 macOS 14 以上。

## 驗證紀錄

原型程式（未放進 repo）：`observe_swizzle`（做法 1）、`observe_xpc`（做法 2）、
`writer`（只寫入指定名稱的剪貼簿，**不碰一般剪貼簿**，用來測量）。

### 2026-12-13，macOS 27.2，測試用的獨立剪貼簿

| 條件 | 做法 1（只靠事件） | 做法 1＋補查 | 做法 2 |
|---|---|---|---|
| 每 1 秒寫一次，5 次 | 5/5 | — | 5/5 |
| 每 0.3 秒，20 次 ×2 輪 | 19、19（第一次事件後漏 1 次） | 20、20 | — |
| 每 0.15 秒，20 次 ×2 輪 | 17、15 | 20、20（其中 1 次是補查抓到的） | — |
| 每 0.05 秒，30 次 ×3 輪 | 22、3、13 | 30、30、30 | 30、30、30 |

- **做法 1 只靠事件的話會漏**：收到事件後，第一次重新登記常常沒生效，漏接大多集中在第一次事件之後。
  解法跟 Deck 一樣，收到事件後再補讀幾次（目前 +15、+50、+150 ms），之後就沒再漏過。
  延遲：事件到處理都在 0 ms 等級。
  **更正（2026-12-14）**：這只適用於這個原型（每收到一次通知就讀一次）。正式版把同時到達的通知
  合併成一次讀取，實測沒有補查也 0 次漏接，見下面「故意植入錯誤」。補查仍保留，用來抓緊接著的第二次寫入。
- **做法 2 不需要補查**：每次推播後送 get-counts＋refresh-cache 重新訂閱。
  除了 `invalidate-cache`，還會收到 `invalidate-entries`。
- 做法 2 的訊息格式（用 lldb 從 CoreFoundation 擷取）：
  ```
  create:        { com.apple.pboard.message, com.apple.pboard.pboardName }
                 → 回覆裡有 com.apple.pboard.uuid / change / generation / isOwner
  get-counts:    { message, uuid, pboardName }
  refresh-cache: { message, includeAvailableData:false, uuid, pboardName }
  request-data:  { message, uuid, pboardName, generation, entry{flavorName,identifier,dataflags,hidden},
                   expectPasteVerificationToken:false }
  ```
  一般剪貼簿的名稱：`Apple CFPasteboard general`。

## 整合版原型：`observe_combined`（未放進 repo）

做法 1、做法 2、慢速定時檢查三種來源，全部交給主執行緒上**同一個處理函式**。處理時先讀 changeCount，
跟上次的值一樣就略過，所以重複的通知不會造成影響。收到事件後一律補查 +15/+50/+150 ms。

- **健康檢查**：每一波變動都記錄哪些來源有通知。某個來源連續 3 波都沒通知，就判定失效，
  之後不再逐次寫記錄，每再漏 10 次就重試一次恢復（做法 2 重新連線、做法 1 重新登記），
  恢復時只寫一行。
- **防 crash**：不用 `!`、不用 `fatalError`；忽略 SIGPIPE；XPC 一律非同步等回覆；
  用世代編號忽略舊連線的事件；重連間隔 1→2→4…最多 60 秒；
  系統醒來（`NSWorkspace.didWakeNotification`）時重新訂閱；做法 1 換實作之前，先保存原本的實作。
- **只負責偵測**：不讀剪貼簿內容，也不寫入。

測試參數：`--pb 名稱`、`--poll 秒`、`--duration 秒`、`--no-swizzle`、`--no-xpc`、
`--kill-xpc-after 秒`（模擬做法 2 斷線）、`--mute-swizzle-after 秒`（模擬做法 1 默默失效）。

### 整合版測試（2026-12-13，每 0.05 秒寫一次，連寫 30 次，除非另外註明）

| 情境 | 結果 |
|---|---|
| 兩種都開 ×2 輪 | 30/30、30/30；先發現的：做法 2 約 80～90%，做法 1 其餘；定時檢查 0 次 |
| 只開做法 1 | 30/30（做法 1 28 次、補查 2 次） |
| 只開做法 2 | 30/30 |
| 第 3 秒切斷做法 2（每 0.1 秒寫一次，60 次） | 60/60；1 秒後自動重連；斷線期間由做法 1 負責 |
| 第 2 秒讓做法 1 默默失效（每 0.3 秒寫一次，30 次） | 30/30；第 3 次就判定失效，之後不再洗版 |
| 兩種同時壞掉，定時檢查每 0.5 秒 | 10/10（做法 2 自動重連後抓到 8 次，定時檢查補 2 次） |
| 輸出管道被關掉（SIGPIPE） | 結束碼 0，沒有 crash |
| 亂給參數 | 結束碼 0，不認得的參數略過，並寫一行記錄 |
| 閒置 | CPU 0.0%，記憶體 10 MB |

還沒測：真的睡眠再醒來、pboard 系統服務真的重啟（會清掉剪貼簿，所以沒有刻意去測）。

### 一般剪貼簿（真實使用）

- 做法 1 開著時，剛好遇到外部連續兩次的變動（差 15 ms 左右）：第一次由事件抓到，第二次由 +15 ms 補查抓到，沒有漏接。
  TeamViewer 寫入時變動次數會跳 2，就是這種情況。

## 負擔量測（2026-12-13）

方法：量測腳本（原型，未放進 repo），往測試剪貼簿寫 200 次（每 0.1 秒一次），用 `ps` 量監看程式和
`pboard` 增加的 CPU 時間；閒置喚醒次數用 `top -stats idlew` 量 30 秒。每組至少跑 2～3 輪，結果很一致。

| 組合 | 監看程式（200 次） | pboard（200 次） |
|---|---|---|
| 沒有監看 | — | 0.07～0.08 秒 |
| 整合版（優化前，3 次補查、每次推播都重新訂閱、每 5 秒定時檢查） | 0.20 秒 | 0.15～0.16 秒 |
| 整合版（優化後） | 0.19～0.20 秒 | 0.15～0.16 秒 |
| 只開做法 1 | 0.13～0.14 秒 | 0.10～0.12 秒 |
| 只開做法 2 | 0.18～0.20 秒 | 0.15～0.16 秒 |
| 整合版＋不寫變動記錄 | 0.19 秒 | 0.15 秒 |
| 做法 2 重新訂閱時只送 get-counts | 0.17～0.18 秒 | 0.13～0.15 秒 |

→ 每次變動：監看程式約 1 ms，pboard 多出約 0.4 ms。**優化前後差異量不出來**。
  原本預估重複訂閱能省一半，但這是錯的：每次變動平均只有約 1.25 則推播，不是 2 則。
  剩下的成本是「收到通知＋讀一次 changeCount」本身就要花的。

閒置 30 秒：

| 組合 | 喚醒次數 | CPU |
|---|---|---|
| 整合版（事件＋每 30 秒定時檢查） | 0 | 0 |
| 只定時檢查，每 0.5 秒（Maccy 預設） | 17 以上 | ≈0 |
| 只定時檢查，每 0.1 秒 | 66 以上 | ≈0 |

採用的設定：補查只留 +15 ms（實測 3 輪 90/90，補查 3 次並沒有比較好）；
做法 2 同一波推播只在最後一則之後 20 ms 重新訂閱一次；同時到達的通知合併成一次讀取；
定時檢查改為每 30 秒。
`--quiet`（不寫變動記錄）和 `--xpc-counts-only`（重新訂閱只送 get-counts，3＋1 輪 120/120）
只留作實驗參數，預設不開：省下的量不出來，而且只送 get-counts 跟 CoreFoundation 和 Deck 的做法不同。

## 預先讀取（真正的修正）

整合版偵測到變動後：

1. 看格式清單（不會叫 TeamViewer 交資料）。如果剪貼簿還是空的，就在 1 秒內分幾次重看
   （10/30/60/120/250/500 ms）。
   **實測：偵測到變動的那一瞬間，剪貼簿是空的（0 項）**。清空時 changeCount 就加 1 了，
   內容是之後用非同步方式送進來的，送進來時 changeCount 不會再變。TeamViewer 寫入時變動次數跳 2，應該也是這種情況。
2. 有 `com.teamviewer.TVClipboard` 標記才繼續；沒有就不碰（Mac 上自己複製的東西不會被讀）。
3. 在新的背景佇列把每一種格式讀一次，預設逾時 10 秒。逾時就寫記錄、放棄那次讀取，偵測照常進行；
   連續 5 次逾時就暫停預先讀取（限制卡住的執行緒數量）。

### 模擬驗證（原型 `promiser`，正式版是 `Sources/cg-promiser`）

模擬程式在測試剪貼簿上放一個帶 TeamViewer 標記的佔位，交資料時需要主執行緒；
接著讓主執行緒等一條背景執行緒「自己讀自己」，模擬 TeamViewer 關閉連線時的情況。

| 情境 | 結果 |
|---|---|
| 沒有預先讀取 ×2 | 2/2 卡死。macOS 自己印出警告：「NSPasteboard: synchronous promise fulfillment requested from a background thread! This is likely to cause problems.」 |
| 有預先讀取，等 1 秒才自己讀 ×5 | 5/5 沒卡；交資料只被呼叫 1 次（預先讀取那次），之後自己讀拿到的是系統存好的資料 |
| 等 0.2 / 0.05 / 0.02 秒才自己讀，各 ×3 | 9/9 沒卡。預先讀取在佔位出現後約 16 ms 內完成 |
| 交資料永遠不回應（`--hang`），逾時設 3 秒 | 3 秒後記錄「⛔ 卡在 public.utf8-plain-text」，之後的變動照常偵測，沒有 crash |

→ 「交過一次資料就不會再被要求」這個 Apple 文件的說法實測成立；修正方式在模擬中有效。
還要靠真實使用確認的：TeamViewer 自己讀的時機會不會比 16 ms 更早；檔案（貼上時才傳）防不了。

## 正式版與測試（2026-12-14）

實驗程式整理成 Swift Package：

```
Sources/ClipGuardCore/   Monitor（去重、補查、健康檢查）、Prefetcher（預先讀取）、
                         XPCSource（做法 2）、Swizzle（做法 1）、Options、Support（Log、Scheduler）
Sources/clipguard/       主程式
Sources/cg-writer/       測試工具：寫入指定名稱的剪貼簿（拒絕寫入 general）
Sources/cg-promiser/     測試工具：模擬 TeamViewer 的佔位與「自己讀自己」（拒絕使用 general）
Tests/ClipGuardCoreTests 單元測試（當時 38 個）：用手動控制的時鐘（ManualScheduler）和假剪貼簿，不用真的等待
Tests/ScenarioTests      情境測試（當時 15 個）：啟動真的執行檔，對真的 pboard 操作，只用另外命名的測試剪貼簿
```

執行：`./test.sh`（全部，約 1 分鐘）、`./test.sh unit`、`./test.sh scenario`。
只有 Command Line Tools 時，`swift test` 找不到 Testing.framework，所以 test.sh 會補上 -F 和 rpath。

結果：53 個測試連跑 4 次都通過。中間曾失敗 1 次：「只開做法 2」那個測試要求 30 次都由做法 2 先發現，
實際上有 1 次是補查先發現。這是斷言寫得太嚴，已改成「做法 2＋補查＝30」。

### 故意植入錯誤（確認測試抓得到）

| 植入的錯誤 | 抓到了嗎 |
|---|---|
| 預先讀取連標記也讀 | ✅ 單元 |
| 剪貼簿空的就放棄、不重看 | ✅ 單元＋情境（模擬程式卡死） |
| 拿掉補查 | ✅ 單元 |
| 漏 4 次才判定失效 | ✅ 單元 |
| 逾時永遠不觸發 | ✅ 單元 |
| 非 TeamViewer 內容也讀 | ✅ 單元 |
| 重連間隔不設上限 | ✅ 單元 |
| 做法 2 收到推播後不重新訂閱 | ✅ 情境 |
| 完全不預先讀取 | ✅ 情境 |
| 預先讀取讀錯格式 | ✅ 情境（讀到的位元組數不對、模擬程式卡死） |
| 斷線後不靠重試重連 | ✅ 情境（原本沒抓到，之後加了專門的測試） |
| 做法 1 的補查延到 4.9 秒 | ❌ 一開始以為是測試漏洞，加了「跳號次數」也照樣通過。查證之後發現：**這一版做法 1 不需要補查也不會漏**（5/5 輪 0 次跳號）。前一天「需要補查才能重新登記」的結論只適用於當時的實驗程式（每收到一次通知就讀一次），已更正 |
| 做法 1 攔截後不呼叫原本的實作 | ❌ 在所有測試情境下偵測和預先讀取都正常，找不到看得到的影響，所以測不到。仍然照 Chromium 的做法呼叫原本的實作 |

測試過程中補強的地方：摘要加入 `jumps`（一次跳號 2 以上的次數，代表中間有變動沒被即時抓到），
所有寫入類的情境都要求 0；預先讀取的情境會檢查讀到的位元組數。

## 自動執行（2026-12-14 安裝）

`./install.sh`：會先跑單元測試，再編譯 release、裝到 `~/Library/Application Support/ClipGuard/`，
用 LaunchAgent `local.clipguard` 在登入後自動執行。`./uninstall.sh` 移除（記錄保留）。

- 記錄：`~/Library/Logs/ClipGuard/clipguard.log`，超過 5 MB 換成 `.1`，最多兩個檔案。
- plist 設定：
  - `LimitLoadToSessionType Aqua`：剪貼簿服務屬於圖形登入的工作階段。
  - `ProcessType Interactive`：預先讀取要搶在 TeamViewer 自己讀之前，不能被當成背景程式降速。
  - `KeepAlive { SuccessfulExit = false }`：當掉才重啟，正常結束不重啟。
- 已驗證：
  - 臨時 launchd 工作（只用測試剪貼簿）：兩種一起 31/31；只用做法 1 30/30；預先讀取讓模擬程式不卡死。
  - `kill -9` 之後 launchd 約 10 秒內自動重啟（runs = 2）。
- 未驗證：
  - 新版 macOS 的貼上權限詢問：在 launchd 底下讀 TeamViewer 內容時會不會跳出來，要等第一次從 PC 複製才知道。
  - 真實的睡眠和喚醒。
- 測試數見 CLAUDE.md。

# 2026-12-14 截圖後卡死：Mac 的內容繞回來

## 現象

ClipGuard 正常執行中，在 Mac 上截圖（存到剪貼簿），準備貼到某個 TeamViewer 連線，TeamViewer 就卡死。
當時開著 4 個連線：2 台 PC，各開 2 個連線。

## 時間線（ClipGuard 記錄＋系統記錄 `log show`）

| 時間 | 事件 |
|---|---|
| .445 | Mac 截圖寫入剪貼簿（沒有 TeamViewer 標記，ClipGuard 照規則不讀） |
| .445～.581 | TeamViewer **沒有讀**這張圖（系統記錄裡這段沒有任何 png 讀取），只把格式清單送出去 |
| .581 | TeamViewer 的 png 佔位蓋掉 Mac 的截圖（使用者沒有在 PC 複製，所以是截圖繞回來） |
| .583 | ClipGuard 預先讀取 png → TeamViewer **主執行緒**進入交資料，再也沒回來 |
| .594 | TeamViewer 某個連線的背景執行緒讀 png，系統記錄 `Will request data from local promisor` 與 `synchronous promise fulfillment requested from a background thread!`，也卡住 |
| +10 s | ClipGuard 記錄 `⛔ 卡在 public.png`；+60 s 系統放棄 ClipGuard 的請求，但 TeamViewer 到 14 分鐘後仍卡著 |

`sample` 兩條執行緒都停在 TeamViewer 自己的程式裡的 `__psynch_cvwait`（等程式內部的事），不是等 pboard。
所以重啟 pboard 或 ClipGuard 都解不開；`kill -TERM` 無效，`kill -KILL` 後 TeamViewer_Service 約 2 秒內自動重開它
（重開後 Dock 會留著「沒有回應」的殘影，見下一節）。

## 每個連線一條執行緒

系統記錄裡讀剪貼簿的 TeamViewer 背景執行緒正好 4 條，每次剪貼簿變動，好幾條在 100～200 ms 內各自去讀，
轉送給自己的 PC。所以**一個連線放上的佔位，其他連線也會去讀**。ClipGuard 先讀過、存好時沒事；
漏讀的那次（19:54:37，文字）其他連線就直接讀到佔位，文字交得出來所以沒卡。

## 推論的循環（沒有從 TeamViewer 端直接證實）

連線 1 把 Mac 截圖（只有格式清單，資料等要用時才拿）寫進 PC 的剪貼簿 → 同一台 PC 的連線 2 看到 PC
剪貼簿變了，送回 Mac → Mac 剪貼簿變成佔位，資料要跟 PC 拿 → PC 那邊又要跟 Mac 拿 → Mac 讀到的是
佔位本身 → 永遠拿不到。同一晚 22:06:06 另一次截圖沒有繞回來，所以不是每次都發生。

## 處理：換回（不是「圖片不讀」）

- 先想過「遇到圖片就不讀」，只能讓主執行緒不被拖進去；背景執行緒照樣卡，關連線視窗時整個停，
  對使用者沒有差別，撤回。
- 只讓同一台 PC 的其中一個連線同步剪貼簿可以切斷循環，但使用者 4 個連線都要同步，不採用。
- 注入 TeamViewer：hardened runtime、沒有 `disable-library-validation`、SIP 開著，
  只能重新簽章，會失去權限設定且每次更新被蓋回，不採用。
- 採用：Mac 複製時把 TeamViewer 會同步的格式（文字、png、tiff、rtf、html）留在記憶體 1 秒；
  1 秒內同類的 TeamViewer 佔位蓋上來，就立刻寫回原內容、不讀那個佔位；每份最多換回 2 次。
- 量測（測試剪貼簿，`clearContents`＋`setData`，各 10 次）：0.1 MB 中位數 0.29 ms；3 MB 0.85 ms；
  8 MB 中位數 2.07 ms、最慢 3.92 ms。比 TeamViewer 自己讀的 13 ms 快。
- 情境測試 `情境：繞回來的佔位`：沒有 ClipGuard 時 13 ms 後自己讀會卡死；有 ClipGuard 時讀到原內容、
  佔位交資料 0 次、換回 1 次；1.5 秒後才來的佔位照常預先讀取、不換回。

## Dock 的「沒有回應」殘影：要重建 launchd 工作

TeamViewer 由 launchd 管（`/Library/LaunchAgents/com.teamviewer.teamviewer.plist`，KeepAlive、ExitTimeOut 10）。
用測試小程式（主執行緒故意卡住）實測，每一步都請使用者看 Dock 的右鍵選單：

| 情況 | Dock | 系統清單（`lsappinfo list`） |
|---|---|---|
| 一般 App 卡住 → `kill -KILL` | 圖示消失，正常 | 立刻清掉 |
| launchd 管的 App 卡住 → `kill -KILL` → launchd 重開 | **一直顯示「沒有回應」** | 舊的那筆留著 `exited-with-subordinates`，它的 coalition 裡裝的是重開的新程式 |
| 再 `launchctl kickstart -k` | （沒改善） | 同一個 coalition，舊的變兩筆 |
| `launchctl bootout` 再 `bootstrap` | **正常（選單是「結束」）** | 舊的全部清掉，新程式有新的 coalition |

原因：launchd 在同一個工作裡重開時沿用 coalition，系統以為舊 App 還有附屬程序，不清登記，
Dock 也就一直綁著舊的狀態。`killall Dock` 也能讓 Dock 正常，但舊登記仍在（只是 Dock 重讀）。
`tv-restart.sh` 因此改成：KILL（卡死時不理 TERM，bootout 要等 10 秒）→ bootout → bootstrap；
舊登記還在才重開 Dock。這個流程還沒在真的 TeamViewer 上跑過。

## 2026-12-14 晚：主動重現（沒有重現）與 PC 端設定

4 個連線（2 台 PC 各 2 個）都開著時，在 Mac 上：

| 做法 | 次數 | 被傳回來 | 卡死 |
|---|---|---|---|
| 程式放一張雜訊 PNG 到剪貼簿，不貼 | 25 | 0 | 0 |
| 真的截圖（使用者自己的截圖工具）後在 PC 貼上 | 約 11 張、12 次貼上 | 0 | 0 |

- 只放、不貼時，TeamViewer 完全不讀 Mac 的圖（只送格式清單，資料等 PC 要時才拿）。
- PC 貼上時，每個連線第一次貼才回 Mac 拿資料，之後用 PC 端已拿到的。
- 有一次截圖後 4 條連線立刻都來讀（沒有貼上），原因不明。
- ClipGuard 每次都在 1～3 ms 內把 Mac 的圖存好；因為沒被蓋掉，沒有觸發換回。

重新看 22:07:44：.445～.581 之間 TeamViewer 沒讀過截圖，所以佔位不可能是「截圖資料」繞回來；
比較可能是**只有格式清單**繞回來（PC A 收到清單放了延後提供的佔位 → 同一台 PC 的另一個連線把清單送回
Mac → Mac 的佔位要跟 PC A 拿，PC A 又要跟 Mac 拿，原圖已被蓋掉）。換回機制針對的就是這個情況。
使用者確認當時沒有在 PC 上複製任何東西。

PC 端：兩台的 Windows「剪貼簿歷程記錄」原本是開的（`HKCU\Software\Microsoft\Clipboard\EnableClipboardHistory`
= 1；Win+V 快速鍵被 KeyMapper 改成 Ctrl+V，但功能本身仍在背景記錄每次變動）。它可能讓 PC 一看到佔位就立刻回頭
要資料，提高循環發生的機會（未證實）。2026-12-14 兩台都改成 0，並在「設定 → 系統 → 剪貼簿」把開關開、關一次，讓背景服務收到通知（只改登錄檔要登出才生效）。
「跨裝置共用」（`EnableCloudClipboard`）沒設定，預設關閉。KeyMapper 本身不讀寫剪貼簿。

之後要確認的：記錄裡出現 `↩︎ … 已換回` 且 TeamViewer 沒卡；或一兩週沒再卡死。再卡死時先照 CLAUDE.md 取證再重開。
