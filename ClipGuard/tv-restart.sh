#!/bin/zsh
# TeamViewer 卡死時用：強制結束 → 重建它的 launchd 工作 → 叫出視窗 → 重新連線。
#   ./tv-restart.sh                重開並連線（有設定 PC 清單的話，見 tv-connect.sh）
#   ./tv-restart.sh --no-connect   只重開
#
# 為什麼要重建工作，而不是 kill 了讓它自己重開（2026-12-14 用測試服務實測，見 NOTES）：
# TeamViewer 是 launchd 管的（/Library/LaunchAgents/com.teamviewer.teamviewer.plist，KeepAlive）。
# kill 之後 launchd 在同一個工作裡重開，新程式沿用舊的程序群組，系統就把舊的那筆
# 一直當成「還有附屬程序」（exited-with-subordinates）留著，Dock 也一直顯示「沒有回應」。
# kickstart -k 一樣沒用；bootout 再 bootstrap 才會換新群組，舊的那筆和 Dock 的殘影一起消失。
# 卡死時主執行緒不處理 TERM，bootout 要等 ExitTimeOut（10 秒），所以先 KILL。
set -u
here=${0:A:h}
domain=gui/$(id -u)
label=com.teamviewer.teamviewer
plist=/Library/LaunchAgents/$label.plist

old=($(pgrep -x TeamViewer))
if (( ${#old} )); then
  echo "結束 TeamViewer（${old[*]}）"
  kill -KILL ${old[@]} 2>/dev/null
fi

if [[ -f $plist ]]; then
  launchctl bootout $domain/$label 2>/dev/null
  for i in {1..30}; do pgrep -x TeamViewer >/dev/null || break; sleep 0.5; done
  if ! launchctl bootstrap $domain $plist 2>/dev/null; then
    echo "重建背景工作失敗，改成直接開啟"
    open -a TeamViewer
  fi
else
  echo "找不到 $plist，改成直接開啟"
  open -a TeamViewer
fi

for i in {1..20}; do pgrep -x TeamViewer >/dev/null && break; sleep 0.5; done
sleep 2

stale() {
  lsappinfo list 2>/dev/null |
    awk '/^ *[0-9]+\) "/{p=($0 ~ /\) "TeamViewer" ASN/)} p && /exited-with-subordinates/{f=1} END{exit !f}'
}
if stale; then
  echo "系統還留著舊的 TeamViewer，重開 Dock 清掉「沒有回應」"
  killall Dock 2>/dev/null
  sleep 1
fi

open -a TeamViewer
echo "TeamViewer 已重開（$(pgrep -x TeamViewer | tr '\n' ' ')）"

if [[ ${1:-} != --no-connect ]]; then
  sleep 3   # 等它登入完成再連線
  "$here/tv-connect.sh"
fi
