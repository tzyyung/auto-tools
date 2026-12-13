# ClipGuard

防止 Mac 版 TeamViewer 因為剪貼簿同步而整個卡死。

用 Mac 透過 TeamViewer 控制 Windows、開著剪貼簿同步時，從 PC 複製東西後，Mac 上的 TeamViewer 偶爾會完全沒反應，只能強制結束，所有連線一起斷掉。ClipGuard 在背景執行：PC 傳來的內容一出現在 Mac 剪貼簿，就先把它讀一次，TeamViewer 就不會卡在「自己等自己」。

- 只處理 TeamViewer 傳過來的內容，在 Mac 上自己複製的東西不會去讀。
- 不修改剪貼簿，不存內容，也不傳到任何地方。
- 剪貼簿變動時才動作，平常不佔 CPU。
- 從 PC 複製**檔案**的情況防不了：檔案要等到在 Finder 貼上時才會真的傳過來。

需要 macOS 14 以上，以及 Command Line Tools（`xcode-select --install`），不需要完整的 Xcode。

## 安裝

```sh
./install.sh
```

會先跑一輪測試，通過才編譯並安裝，之後每次登入都會自動執行，意外結束也會自動重新啟動。改了程式之後再執行一次 `./install.sh` 就會更新。

移除：

```sh
./uninstall.sh
```

## 確認它有在運作

記錄檔是 `~/Library/Logs/ClipGuard/clipguard.log`，超過 5 MB 會換新檔，最多保留兩個。

| 記錄裡看到 | 代表 |
|---|---|
| `預先讀取 TeamViewer 內容…` | 從 PC 複製的內容已經先讀過一次，正常 |
| `⛔ 預先讀取…超過 10 秒沒完成` | TeamViewer 在交資料時就已經卡住了。請記下時間，看那時候 TeamViewer 有沒有卡死 |
| `做法1 判定失效` 或 `做法2 判定失效` | 兩種偵測方式壞了一種，另一種會接手。macOS 更新後如果一直出現，請執行 `./test.sh unit` |
| `兩種事件都沒通知，是定時檢查發現的` | 兩種偵測方式都沒反應，改靠每 30 秒一次的檢查。如果經常出現，代表 macOS 改了內部做法 |

如果 TeamViewer 還是卡死，請記下時間，並看 `/Library/Logs/DiagnosticReports/` 裡有沒有新的 `TeamViewer_*.hang`。

## 測試

```sh
./test.sh            # 全部（約 1 分鐘）
./test.sh unit       # 只跑單元測試（不到 1 秒）
./test.sh scenario   # 只跑情境測試
```

測試只會用名稱以 `cg-test-` 開頭的測試剪貼簿，不會動到你平常用的剪貼簿。
