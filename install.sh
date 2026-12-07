#!/bin/zsh
# Install SongFacts as a login item (LaunchAgent).  Usage: ./install.sh [uninstall]
set -euo pipefail
cd "${0:A:h}"

LABEL=com.pruzicka.song-facts
PLIST=~/Library/LaunchAgents/$LABEL.plist
BIN=~/Applications/SongFacts.app/Contents/MacOS/SongFacts

launchctl bootout gui/$UID/$LABEL 2>/dev/null || true
pkill -x SongFacts 2>/dev/null || true

if [[ "${1:-}" == "uninstall" ]]; then
  rm -f "$PLIST"
  rm -rf ~/Applications/SongFacts.app
  echo "Uninstalled. (Cache ~/Library/Caches/song-facts and ~/Music/song-facts.md kept.)"
  exit 0
fi

./build.sh

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>$LABEL</string>
    <key>ProgramArguments</key><array><string>$BIN</string></array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key><dict><key>SuccessfulExit</key><false/></dict>
    <key>ProcessType</key><string>Interactive</string>
    <key>StandardErrorPath</key><string>$HOME/Library/Logs/song-facts.log</string>
</dict>
</plist>
EOF

launchctl bootstrap gui/$UID "$PLIST"
echo "Installed and started. Log: ~/Library/Logs/song-facts.log"
