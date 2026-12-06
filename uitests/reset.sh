#!/bin/zsh
# reset persisted app prefs (multi-race off, no restored live race) in the simulator's app container
D=3DED11B3-B038-4EC5-8E1B-F1F347C8822B
xcrun simctl terminate $D com.example.DockTimer 2>/dev/null
C=$(xcrun simctl get_app_container $D com.example.DockTimer data)
P=$C/Library/Preferences/com.example.DockTimer.plist
plutil -replace labsMultiRace -bool ${1:-false} $P
plutil -remove liveRace $P 2>/dev/null
plutil -remove liveHeats $P 2>/dev/null
true
