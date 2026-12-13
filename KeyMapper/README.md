# KeyMapper

在 Windows 上把「從 Mac 遠端送來的快捷鍵」轉成 Windows 的快捷鍵，並讓 herdr 桌面版可以用滑鼠中鍵貼上。

- 用 Mac 透過 TeamViewer 控制 Windows 時，Cmd 會變成 Alt 或 Win，`Cmd+C` 就不是複製。KeyMapper 把 `Alt+C`、`Win+C` 轉成 `Ctrl+C`（V、X、A、Z、S、F 同理）。
- herdr 桌面版接管了滑鼠，中鍵不會貼上。KeyMapper 只在 herdr 視窗裡把中鍵轉成 `Shift+中鍵`，其他程式的中鍵不受影響。
- 畫面右下角會即時顯示「收到什麼鍵 → 轉成什麼鍵」，方便確認。

## 使用

1. 第一次使用先點兩下 `build.cmd`，會在同一個資料夾產生 `KeyMapper.exe`。用的是 Windows 10/11 內建的 .NET Framework 4.8 編譯器，不需要安裝任何東西。
2. 點兩下 `KeyMapper.exe`，右下角系統匣會出現藍色 **K** 圖示。
3. 要開機自動啟動：在圖示上按右鍵，勾選「開機自動執行」。

### 系統匣右鍵選單

| 項目 | 作用 |
|---|---|
| 顯示按鍵監看視窗 | 列出每個按鍵/中鍵事件：時間、來源（實體鍵盤／注入）、收到、送出、游標下的視窗。雙擊圖示也能開 |
| 暫停對應 | 只監看不轉換，圖示變灰 |
| 畫面浮動提示 (OSD) | 關閉／只顯示有轉換的／組合鍵都顯示／所有按鍵都顯示 |
| 編輯設定檔 | 用記事本開 `keymap.json` |
| 重新載入設定 | 存檔時其實會自動重新載入，這個是手動版 |
| 開機自動執行 | 寫入目前使用者的開機啟動項目 |

## 設定檔 `keymap.json`

放在 exe 旁邊，**存檔後自動套用**；格式錯誤時會跳通知並沿用舊設定。

### 鍵盤規則

```json
"mappings": [
  { "from": ["Alt+C", "Win+C"], "to": "Ctrl+C", "note": "複製" },
  { "from": ["Alt+Shift+Z", "Win+Shift+Z"], "to": "Ctrl+Y", "note": "重做" }
]
```

- `from`：一個組合或多個組合（陣列）；`to`：要送出的組合。
- 修飾鍵寫法：`Ctrl` / `Alt` / `Shift` / `Win`。按鍵：`A`～`Z`、`0`～`9`、`F1`～`F24`、`Enter`、`Tab`、`Space`、`Esc`、`Backspace`、`Delete`、`Home`、`End`、`PageUp`、`PageDown`、`Left`、`Right`、`Up`、`Down` 等。
- 比對是「完全相同的修飾鍵」：`Alt+C` 不會吃到 `Alt+Shift+C`。

### 滑鼠規則

```json
"mouseMappings": [
  { "from": "Middle", "to": "Shift+Middle", "processes": ["herdr-app.exe"], "note": "herdr 中鍵貼上" }
]
```

- `from`：`Middle`、`X1`、`X2`（側鍵），可加修飾鍵。
- `to`：滑鼠鍵（如 `Shift+Middle`）或鍵盤組合（如 `Ctrl+Shift+V`）。
- `processes`：只在游標下的視窗屬於這些程式時生效；不寫就是所有程式。
- 可再加 `titleStartsWith` 或 `titleContains` 限定視窗標題。程式名稱和標題可在監看視窗的「視窗」欄看到。

### 浮動提示

| 欄位 | 值 |
|---|---|
| `osd` | `off` / `mapped`（只顯示有轉換的）/ `combos`（含 Ctrl/Alt/Win 的組合）/ `all` |
| `osdDurationMs` | 顯示幾毫秒，預設 1500 |
| `osdPosition` | `bottomRight` / `bottomCenter` / `topRight` / `topCenter` |

## 限制

- 以「系統管理員身分」執行的視窗不會被轉換（Windows 的安全限制）。需要的話，KeyMapper 也要以系統管理員身分執行。
- 預設同時開著 Alt 和 Win 兩組規則，所以 Windows 本身的 `Win+V`（剪貼簿歷史）、`Win+S`、`Win+X`、`Win+A` 與程式選單的 `Alt+F` 等會被蓋掉。確認 Cmd 送來的是哪一種後，把另一組刪掉即可。

## 疑難排解

1. 打開監看視窗，按一次有問題的組合，看「收到」欄實際是什麼鍵。
2. 看 exe 旁邊的 `keymapper.log`：記錄轉換、滑鼠事件、設定載入結果（一般打字不記錄；超過 1MB 自動清空）。
3. 規則沒生效：確認監看視窗「收到」的組合和 `from` 完全一致（含 Shift），滑鼠規則確認「視窗」欄的程式名稱。

## 開發

給維護者（包含 Claude）的說明在 `CLAUDE.md`：編譯部署用 `deploy.ps1`，驗證用 `tools\verify.ps1`。
