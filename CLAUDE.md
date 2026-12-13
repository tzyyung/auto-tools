# auto-tools

個人小工具集合，每個工具一個子資料夾，各自有 `CLAUDE.md`（給 Claude 的開發說明）與 `README.md`（使用說明）。改某個工具前先讀它自己的 CLAUDE.md。

| 工具 | 說明 |
|---|---|
| `KeyMapper/` | Windows 系統匣按鍵/滑鼠對應器（Mac → TeamViewer → Windows；herdr 中鍵貼上） |
| `ClipGuard/` | macOS 背景程式（Swift Package）：預先讀取 TeamViewer 放到剪貼簿的佔位，避免 TeamViewer 卡死 |

## 環境

- 公開的 GitHub repo `tzyyung/auto-tools`：不要提交記錄檔、當機報告、個人名稱、電腦名稱或絕對路徑。
- 沒有 CodeGraph 索引（無 `.codegraph/`）：直接用 Read/Grep/Glob 讀檔。
- 工具各自的執行平台不同，以各工具的 CLAUDE.md 為準：
  - `KeyMapper/`：Windows 11；腳本以 Windows PowerShell 5.1 為準（`.ps1` 保持純 ASCII，或存成 UTF-8 with BOM）。
  - `ClipGuard/`：macOS 14 以上，只有 Command Line Tools（沒有 Xcode）。
- 使用者從 Mac 遠端操作 Windows（TeamViewer），常用 herdr 桌面版（`herdr-app.exe`）開 Claude Code。

## 做事方式

- 回覆用中文。
- 修問題要找到根本原因：先查官方 API 文件，用實驗定位是哪一層出錯，再照文件的正規做法修；不要停在「這樣改就好了」的繞道。
- 「完成」要有實測證據（自動化驗證的 PASS/FAIL、實機截圖），並清楚說明哪些有驗證、哪些沒有。
