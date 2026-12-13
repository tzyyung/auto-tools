#!/bin/zsh
# Stop clipguard and remove the login item and program. Logs are kept.
LABEL=local.clipguard
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null && echo "已停止" || echo "原本就沒有在執行"
rm -f "$HOME/Library/LaunchAgents/$LABEL.plist"
rm -rf "$HOME/Library/Application Support/ClipGuard"
echo "已移除。記錄保留在 ~/Library/Logs/ClipGuard（不需要可以自行刪除）"
