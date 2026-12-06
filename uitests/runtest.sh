#!/bin/zsh
# usage: runtest.sh Class/testName  (resets prefs first)
cd /Users/bryan/DockTimer/uitests
zsh reset.sh ${2:-false}
xcodebuild test -project DockUITests.xcodeproj -scheme DockUITests -destination 'id=3DED11B3-B038-4EC5-8E1B-F1F347C8822B' -derivedDataPath /private/tmp/claude-501/s/985691469281/scratchpad/dd-ui -only-testing:DockUITests/$1 2>&1 | grep -E "ALIVE|LT |NOTE|SETTLE|CLOCK|RACEROT|SWROT|RAPID|error:|Test Case.*(passed|failed)"
zsh fix.sh
