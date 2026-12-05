#!/bin/bash
# Builds Dock Timer's Mac receiver, keeps it running whenever you are logged in, and shows the
# pairing code. Videos from the paired iPhone arrive in ~/DockTimerVideos.
#   bash scripts/mac-receiver/install.sh            install (or update) and show the pairing code
#   bash scripts/mac-receiver/install.sh --remove   stop it and remove it (videos are kept)
set -euo pipefail
cd "$(dirname "$0")"
LABEL=com.docktimer.receiver
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
BIN="$HOME/.docktimer/receiver"

launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
if [ "${1:-}" = "--remove" ]; then
  rm -f "$PLIST" "$BIN"
  echo "Receiver removed. Your videos are still in ~/DockTimerVideos."
  exit 0
fi

mkdir -p "$HOME/.docktimer" "$HOME/DockTimerVideos" "$HOME/Library/LaunchAgents"
chmod 700 "$HOME/.docktimer"
swiftc -O -o "$BIN" main.swift ../../DockTimer/MacLinkWire.swift
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>$BIN</string><string>run</string></array>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$HOME/.docktimer/receiver.log</string>
  <key>StandardErrorPath</key><string>$HOME/.docktimer/receiver.log</string>
</dict></plist>
PLIST
launchctl bootstrap "gui/$(id -u)" "$PLIST"
"$BIN" pair
[ "${1:-}" = "--quiet" ] || open "$HOME/.docktimer/pair.png"
