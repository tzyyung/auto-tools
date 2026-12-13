#!/bin/zsh
# Install clipguard as a per-user LaunchAgent (starts at login, restarts if it crashes).
#   ./install.sh            build, run unit tests, install, start
# Files:
#   ~/Library/Application Support/ClipGuard/clipguard     the program
#   ~/Library/LaunchAgents/local.clipguard.plist          the login item
#   ~/Library/Logs/ClipGuard/clipguard.log (+ .1)         log, 5 MB × 2
# Remove with ./uninstall.sh
set -e
setopt pipefail   # a failing test must stop the install, not just the grep after it
cd "$(dirname "$0")"

LABEL=local.clipguard
APPDIR="$HOME/Library/Application Support/ClipGuard"
BIN="$APPDIR/clipguard"
LOGDIR="$HOME/Library/Logs/ClipGuard"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

# The paths go into an XML plist unescaped: refuse anything that would break it.
case "$HOME" in
  *[\&\<\>\"\']*) echo "❌ 使用者資料夾路徑含有 & < > \" ' 字元，無法安裝"; exit 1 ;;
esac

echo "== 單元測試"
./test.sh unit | grep -E "Test run with|✘"
echo "== 編譯"
swift build -c release 2>&1 | tail -1

echo "== 安裝"
mkdir -p "$APPDIR" "$LOGDIR" "$HOME/Library/LaunchAgents"
chmod 700 "$APPDIR" "$LOGDIR"
# Stop the running copy first so the binary isn't replaced under it.
launchctl bootout "$DOMAIN/$LABEL" 2>/dev/null || true
cp .build/release/clipguard "$BIN.new"
# Ad-hoc signature with a fixed identifier, so the system sees the same
# program name across rebuilds.
codesign -f -s - -i "$LABEL" "$BIN.new"
mv -f "$BIN.new" "$BIN"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>$BIN</string>
    <string>--log</string><string>$LOGDIR/clipguard.log</string>
    <string>--log-max-mb</string><string>5</string>
  </array>
  <!-- The pasteboard server belongs to the GUI login session. -->
  <key>LimitLoadToSessionType</key><string>Aqua</string>
  <key>RunAtLoad</key><true/>
  <!-- Restart after a crash; a normal exit (SIGTERM, logout) stays stopped. -->
  <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
  <!-- Prefetch must finish before TeamViewer reads its own data: no background throttling. -->
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$LOGDIR/stdout.log</string>
  <key>StandardErrorPath</key><string>$LOGDIR/stderr.log</string>
</dict>
</plist>
EOF
plutil -lint "$PLIST" >/dev/null

launchctl bootstrap "$DOMAIN" "$PLIST"
sleep 1.5
if launchctl print "$DOMAIN/$LABEL" 2>/dev/null | grep -q "state = running"; then
  echo "✅ 已啟動，記錄：$LOGDIR/clipguard.log"
  tail -3 "$LOGDIR/clipguard.log"
else
  echo "❌ 沒有啟動成功"
  launchctl print "$DOMAIN/$LABEL" 2>&1 | grep -E "state|last exit" || true
  tail -5 "$LOGDIR/stderr.log" 2>/dev/null || true
  exit 1
fi
