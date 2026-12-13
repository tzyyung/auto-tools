# ClipGuard

macOS 背景程式（LaunchAgent）：偵測剪貼簿變動，遇到 TeamViewer 放的「佔位」就立刻把每種格式讀一次，避免 TeamViewer 讀自己的佔位時自己等自己而卡死。使用說明見 README.md；研究過程、量測數據與更正見 NOTES.md。

## 指令

```sh
./test.sh                 # 全部測試，結尾印 "Test run with N tests … passed"
./test.sh unit            # 單元測試（手動時鐘＋假剪貼簿，不到 1 秒）
./test.sh scenario        # 情境測試（啟動真的執行檔、對真的 pboard 操作，約 1 分鐘）
./install.sh              # 單元測試 → release 編譯 → 裝成 LaunchAgent local.clipguard → 啟動並確認
./uninstall.sh
.build/debug/clipguard --pb cg-test-x --duration 10 --summary-json   # 手動在測試剪貼簿上跑
```

只有 Command Line Tools、沒有 Xcode：`swift test` 找不到 `Testing.framework`（XCTest 也沒有）。一律用 `test.sh`，它會補 `-F` 與 rpath。
改完程式一律 `./test.sh` 全部通過才算完成；有改執行時行為就再 `./install.sh`，並看 `~/Library/Logs/ClipGuard/clipguard.log`。

## 架構

| 位置 | 職責 |
|---|---|
| `ClipGuardCore/Monitor` | 三種來源（做法 1、做法 2、定時檢查）的通知合併成一次讀 changeCount；+15 ms 補查；健康檢查（連漏 3 波判定失效，之後安靜、每 10 次重試） |
| `ClipGuardCore/Prefetcher` | 有 `com.teamviewer.TVClipboard` 標記才在背景讀所有格式；剪貼簿暫時是空的就在 1 秒內重看；逾時 10 秒、連續卡 5 次就暫停 |
| `ClipGuardCore/Swizzle` | 做法 1：換掉自己程式裡 `_CFPasteboardCache -setChangeCount:`（Chromium 的做法） |
| `ClipGuardCore/XPCSource` | 做法 2：直接向 `com.apple.pasteboard.1` 訂閱失效通知（Deck 的做法）；非同步、世代編號、退避重連 |
| `ClipGuardCore/Options` | 參數解析：不認得或不合理的值只警告並略過，不結束 |
| `ClipGuardCore/Support` | `Log`、`RotatingFileLog`、`Scheduler`、`TestPasteboard`（測試剪貼簿名稱白名單） |
| `clipguard/main.swift` | 組裝、定時檢查 Timer、醒來重新訂閱、SIGINT/SIGTERM、測試用參數 |
| `cg-writer`、`cg-promiser` | 測試工具：寫入測試剪貼簿；模擬 TeamViewer 的佔位與「自己讀自己」 |

Monitor／Prefetcher 不直接用時間與佇列，都透過 `Scheduler`／`Executor` 注入，所以單元測試可以用 `ManualScheduler` 快轉時間、讓背景工作「永遠不回來」來模擬卡住。

## 絕對不能違反

- **不可讀 Mac 自己複製的內容**：只有帶 TeamViewer 標記的才預先讀取。讀到的資料只算位元組數，不存、不記錄、不外傳。
- **記錄檔不可寫剪貼簿內容**：只寫時間、變動次數、格式名稱、位元組數、耗時。記錄檔權限 0600、資料夾 0700。
- **測試不可碰使用者的剪貼簿**：測試工具只接受 `TestPasteboard.isAllowed` 通過的名稱（`cg-test-` 開頭）。要用白名單，不能用黑名單：`NSPasteboard(name: "Apple CFPasteboard general")` 就是使用者的剪貼簿。危險名稱只放在單元測試裡檢查 `isAllowed`，**不要**傳給真的執行檔。
- **不可 crash**：不用 `!`、`fatalError`、`try!`；忽略 SIGPIPE；XPC 一律非同步等回覆。
- **不可在主執行緒讀 TeamViewer 的資料**：它可能正卡住，預先讀取一律在新的背景佇列，有逾時。
- 做法 1 換實作前先檢查型別編碼是 `v20@0:8i16`，不符就不換；換掉後仍呼叫原本的實作。
- 做法 2 只送 create / get-counts / refresh-cache（`includeAvailableData = false`），**不送 request-data**：內容一律透過公開的 `NSPasteboard` 讀。

## 陷阱

- 偵測到變動的那一瞬間剪貼簿常常是空的：changeCount 在清空時就加 1，內容之後才送進來且不再加 1。所以要重看，不能看到空的就放棄。
- TeamViewer 寫一次，changeCount 會跳 2。
- 兩種做法都用到 Apple 沒公開的機制，macOS 更新後可能失效。`swizzleTargetStillMatchesThisMacOS` 這個單元測試會直接檢查。
- LaunchAgent 要 `LimitLoadToSessionType Aqua`（剪貼簿屬於圖形登入的工作階段）、`ProcessType Interactive`（預先讀取要搶在 TeamViewer 之前，不能被降速）。
- `install.sh` 用 zsh 並開 `pipefail`；測試結果是接到 grep 的，沒有 pipefail 測試失敗也會繼續安裝。
- 情境測試中「只開做法 2」可能有 1 次由補查先發現，這是正常的；斷言用「做法 2＋補查＝總數」。

## 資安

- 只以使用者身分執行，不需要 root、不關 SIP、不注入 TeamViewer，也不需要任何權限設定。
- 不連網路。唯一的對外連線是本機的系統剪貼簿服務。
- 安裝位置與記錄都在使用者自己的 `~/Library` 底下，資料夾權限 0700。
- repo 是公開的：不要提交記錄檔、當機報告、lldb 輸出、使用者名稱、電腦名稱或絕對路徑（`.gitignore` 已排除 `*.log` 與 `.build/`）。

## 測試

單元 51 個、情境 16 個（參數化展開後共 67 個），全部通過（2026-12-14）。另外故意植入 13 種錯誤，有 11 種被抓到；沒抓到的 2 種的查證結果見 NOTES.md。

## 已知待辦

- 新版 macOS 的「允許貼上」詢問：在 LaunchAgent 底下讀 TeamViewer 內容時會不會跳出來，還沒有真實資料。
- 真實的睡眠與喚醒、系統剪貼簿服務重啟（重啟會清掉剪貼簿，沒有刻意測）都還沒驗證。
- 真實使用中 TeamViewer 自己讀的時間會不會比預先讀取（約 16 ms）更早，要看一週的記錄。
- 檔案防不了。
