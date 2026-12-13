# KeyMapper

Windows 系統匣程式：使用者從 Mac 透過 TeamViewer 遠端控制這台 Windows，把收到的 Alt/Win+鍵轉成 Ctrl+鍵；在 herdr 桌面版（`herdr-app.exe`）裡把中鍵轉成 Shift+中鍵（貼上）。使用說明見 README.md。

## 指令

```powershell
powershell -ExecutionPolicy Bypass -File deploy.ps1          # 編譯 → 停掉執行中的 KeyMapper → 替換 exe → 重啟
powershell -ExecutionPolicy Bypass -File tools\verify.ps1    # 自動驗證（需 KeyMapper 執行中），結尾印 RESULT: ALL PASS / FAILED
powershell -ExecutionPolicy Bypass -File tools\test-herdr.ps1 -Times 3   # herdr 實機中鍵貼上測試（會真的貼上剪貼簿！）
```

`build.cmd` 只編譯，KeyMapper 執行中時會因 exe 被鎖而失敗（CS0016），平常用 `deploy.ps1`。
改完程式一律 `deploy.ps1` + `tools\verify.ps1`，全 PASS 才算完成；動到滑鼠/herdr 相關再跑 `test-herdr.ps1` 看截圖（存在 `%TEMP%\keymapper-verify\`）。

## 架構（全部在 KeyMapper.cs）

| 區段 | 職責 |
|---|---|
| `Native` | Win32 P/Invoke 與結構 |
| `Mods` / `KeyNames` / `Combo` | 修飾鍵位元、按鍵名稱 ↔ VK、`"Alt+Shift+Z"` 解析 |
| `MouseButtons2` / `MouseRule` | 滑鼠規則（Middle/X1/X2，依「游標下視窗」的程式名與標題比對） |
| `Config` | 讀 keymap.json；`DefaultJson` 是檔案不存在時產生的預設內容 |
| `KeyboardHook` | 鍵盤 + 滑鼠低階 hook（WH_KEYBOARD_LL / WH_MOUSE_LL）、規則比對、注入 |
| `OsdForm` / `MonitorForm` | 浮動提示、監看視窗 |
| `App` | 系統匣、設定檔自動重載（FileSystemWatcher）、keymapper.log、開機自動執行 |

## 絕對不能違反

- **不可在 hook 回呼內呼叫 SendInput**。一律用 `SendLater()`（`Defer` → `BeginInvoke`，回呼返回後才送）。在回呼內送時，注入事件要再經過本程式自己的 hook，但執行緒正卡在回呼裡 → 互等到 hook 逾時（實測約 300ms），逾時後系統把原始事件照常往下傳，`return 1` 吞掉失效 → 應用程式收到原始+注入兩份（herdr 因此貼兩次）。逾時累積還會讓 Windows 悄悄移除 hook。2026-12 用 MouseProbe 實測確認過。
- **辨認自己注入的事件用 `dwExtraInfo == Magic (0x4B4D4150)`**，不可用 `LLKHF_INJECTED` / `LLMHF_INJECTED`：TeamViewer 送進來的使用者輸入也帶 injected 旗標。
- **放開 Alt/Win 前後要送遮罩鍵 VK 0xE8**（`BuildModWrap`），否則會觸發 Alt 選單列或開始功能表。
- hook 回呼裡取視窗標題用 `InternalGetWindowText`（不對目標視窗送訊息，目標當掉也不會卡住 hook），不要改成 `GetWindowText`。

## 陷阱

- 編譯器是 Windows 內建 .NET Framework 4.x 的 csc → **只能用 C# 5**：不能用 `$""`、`?.`、`nameof`、`=>` 成員、`out var`、屬性初始值。
- 原始碼含中文，csc 必須加 `/codepage:65001`。
- `Combo` 類別內有欄位叫 `Mods`，會遮蔽 `Mods` 類別；在 `Combo` 裡要寫 `KeyMapper.Mods.Ctrl`。
- `build.cmd` 不能有中文（cmd 解析 UTF-8 會壞）；`.ps1` 一律純 ASCII（Windows PowerShell 5.1 會把無 BOM 的 UTF-8 讀成亂碼）。
- 改了 keymap.json 的預設規則，要同步改 `Config.DefaultJson`。
- keymap.json 用 `JavaScriptSerializer` 解析：不支援註解，說明文字放在 `"xxx說明"` 欄位。

## 已知待辦

- hook 回呼與 UI / 寫 log / 重載設定共用同一執行緒；UI 執行緒被卡住時仍可能讓 hook 逾時。正式解法：hook 移到專屬執行緒，其他工作移出（使用者 2026-12-13 決定先不做）。
- 尚未確認 Mac 的 Cmd 經 TeamViewer 後變成 Alt 還是 Win；確認後刪掉 keymap.json 中用不到的那組，以還原 Windows 原生的 Win+V/S/X/A 或 Alt+F 等。
- 以系統管理員身分執行的視窗不受影響（UIPI）；要支援需以最高權限啟動 KeyMapper。
