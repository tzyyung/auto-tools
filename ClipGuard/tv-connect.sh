#!/bin/zsh
# 一次開好所有 TeamViewer 連線。
# PC 清單放在 ~/.config/clipguard/teamviewer-ids（不在 repo 裡）：一行一個 TeamViewer ID，
# 同一台要開兩個連線就寫兩行；# 開頭是註解。例：
#   123456789   # 公司 PC
#   123456789   # 公司 PC 第二個連線
#   987654321   # 家裡 PC
#
# 用 TeamViewer 登記的 tvcontrol1:// 網址開連線。這個網址格式官方文件沒有寫，
# 是常見用法；PC 要在你的「電腦與聯絡人」裡（或設好輕鬆存取），才不用輸入密碼。
set -u
list=~/.config/clipguard/teamviewer-ids
gap=${TV_CONNECT_GAP:-3}   # 每個連線之間等幾秒

if [[ ! -f $list ]]; then
  mkdir -p ${list:h} && chmod 700 ${list:h}
  print -r -- "# 一行一個 TeamViewer ID；同一台開兩個連線就寫兩行" > $list
  chmod 600 $list
  echo "還沒有 PC 清單。請把 TeamViewer ID 填進 $list 再執行一次。"
  exit 1
fi

ids=($(sed -e 's/#.*//' -e 's/[^0-9]//g' $list | grep -v '^$'))
if ! (( ${#ids} )); then
  echo "$list 裡沒有 ID。"
  exit 1
fi

n=0
for id in $ids; do
  (( n++ ))
  echo "連線 $n/${#ids}：$id"
  open "tvcontrol1://control?device=$id"
  (( n < ${#ids} )) && sleep $gap
done
