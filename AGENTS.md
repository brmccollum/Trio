# Dock Timer — notes for coding agents (Codex)

iPhone stopwatch for timing sprint kayak/canoe finishes. SwiftUI, iOS 16+, one Xcode project, no packages.
Owner: Bryan (coach). Users: coaches on a dock, often with wet hands; keep the main screens simple.
User-facing guide: `README.md`. Read it first.

## Build and check

- Simulator build (fast check):
  `xcodebuild -project DockTimer.xcodeproj -scheme DockTimer -destination 'generic/platform=iOS Simulator' build`
- Always also do a **Release** build before shipping (`-configuration Release`): the CI release build once
  failed on an expression the debug build accepted ("unable to type-check this expression in reasonable time").
- New Swift files must be added to `DockTimer.xcodeproj/project.pbxproj` by hand (PBXBuildFile, PBXFileReference,
  group, Sources phase). IDs look like `D0C000000000000000000027`; **grep that an ID is unused first** (one reuse
  broke the project). `plutil -lint` the file after editing.
- The simulator has **no camera, no ARKit, no speech recognition**. Camera/AR/listening features can only be checked
  on a real phone. This Mac has been heavily loaded; booting two simulators at once has hung it. Prefer one.
- `scripts/two-phone-sim.sh` opens a simulated "Start phone" (starter) to pair with a real iPhone as the finish phone.

## Ship to TestFlight

Builds run on GitHub Actions in the owner's Trio fork, which holds the signing secrets:
- Remote `trio` = github.com/brmccollum/Trio, branch **`docktimer`** (only this app; never touch Trio's `main`).
- `git push trio main:docktimer` after changing the file `TRIGGER` starts a build ("Build Dock Timer").
  Watch with `gh run list -R brmccollum/Trio -b docktimer`. Don't start a second build while one is running
  (they can collide on the TestFlight build number).
- Also push `origin` (GitLab brmcc/DockTimer) and `github` (github.com/brmccollum/DockTimer) to keep them in step.
- Internal tester group "Me" gets every build automatically.

## Layout

- `ContentView.swift` main screen (Stopwatch / Video modes); `TapPad.swift` raw-touch pad (fires on finger-down,
  hardware timestamp); `RaceTimer.swift` race model + persistence (`Documents/races.json`, all new `Race` fields
  must be optional so old saves load).
- Video: `VideoRecorder.swift` (240 fps, frame times on the touch clock), `VideoTrim.swift` (cuts a recording to
  2.5 s either side of the finishes by copying frames from a key frame; no re-encode), `VideoReviewView.swift`, `ClipExporter.swift`.
- Start: `StartLink.swift` (two-phone link via ntfy.sh + SNTP shared clock; starter screen), `GoListener.swift` +
  `OnsetFinder.swift` (hear "go" on the radio), Start page = `AdjustStartView` in `HistoryView.swift`.
- Labs (History > Labs, behind a "Labs features on" switch): `Labs.swift`, `LabsData.swift` (GPS/time tags, upload,
  distance), `LineScan.swift` (photo finish), `MultiRace.swift` (up to 4 races at once), `StartCam.swift` (starter
  films 2 s before to 5 s after each START), `CourseView.swift` (virtual lines and buoys on a map).

## Open work (updated 2026-12-04, build 21)

Build 21 shipped the fixes for the 2026-12-02 list (Course encode recursion, "Start another race" on the multi-race
board, the simulator script printing its build, the Labs course camera) plus one-tap STOP, the pad starting the next
race from the stopped screen, and video cut down to the finishes (`VideoTrim.swift`, History > Video storage).

Not yet checked on a real phone (the simulator has no camera): the course camera (`CourseCameraView.swift`), the cut
after STOP on real 240 fps footage, and starting the next race while the last video is still saving. The cut itself
was checked on the Mac against generated HEVC movies (with and without frame reordering).

Build 22 added: Listen for Go also hears "start" and "set, up"; Labs "Send videos to my Mac" (`MacLink.swift`,
`MacLinkWire.swift`, receiver in `scripts/mac-receiver`, installed on Bryan's Mac as LaunchAgent
`com.docktimer.receiver`, videos in `~/DockTimerVideos`, key in `~/.docktimer/key`: never print or commit it).
Checked simulator-to-Mac; not yet from a real phone (local-network prompt, QR scan through the Camera app).
`DockTimer/Info.plist` holds only the keys Xcode can't generate (Bonjour service, URL scheme); the rest are still
`INFOPLIST_KEY_` build settings.

Build 24 added Labs voice notes (`VoiceNotes.swift`: pure word matching, tested on the Mac; `GoListener.onWords`
feeds it; `Race.title/racers/heardNotes`) and the per-finish "your tap was X late" line in video review
(`Race.tapOffsets`). Build 25 made voice notes work on the multi-race board (notes go to the newest heat). Speech can't run in the simulator, so voice notes are untested on a phone: expect to tune
name spelling (the recogniser may spell roster names differently; `heardNotes` shows what it wrote).

Build 26: a running race survives the app closing (`LiveStamp` + `liveRace` / `liveHeats` in UserDefaults, restored in
`RaceTimer.init` and `HeatBoard.init`; checked in the simulator across kill and relaunch). The partial video is still
lost on a crash; `movieFragmentInterval` on the writer would fix that but needs a real phone to check the cut.

Build 27: race sound (`RaceSound.swift`, AVAudioRecorder to `Documents/Sounds/<id>-race.m4a`, `Race.sound/soundStart`;
kept apart from the video so exports stay silent, which Bryan asked for), sent to the Mac as `.m4a`; names row in video
review (`RaceTimer.setName`, names now move with their times via `Race.setFinishes`). Untested on a phone: the
recorder running alongside GoListener's audio engine.

Build 31: Apple Watch tap pad. Target `DockTimerWatch` (single-target watchOS app, sources in `DockTimerWatch/`,
embedded in the iPhone app; project IDs `D0C0000000000000000A....`). `WatchRace` stamps touches and sends them over
WatchConnectivity as phone-clock times (offset measured by ping round trips); `DockTimer/WatchLink.swift` receives and
`ContentView.watchEvent` applies them. The fastlane lanes register and sign `<bundle>.watchkitapp` and pass
`IOS_BUNDLE_ID` so the watch knows its companion. Seen only in simulators, never on a real watch or paired.

Build 35: History > Video storage > Back up copies every race video to Photos once (`PhotoSaver.backUp`, file names
remembered in UserDefaults `photosSaved`). Untested on a phone (the Photos prompt, large files).

Build 37: landscape on the main one-race screen (`ContentView.landscape`, `OrientationLock` + `AppDelegate` in
`DockTimerApp.swift`; every other screen is held upright; a running race holds its orientation). The camera follows
via `VideoRecorder.setOrientation` (writer transform and preview connection). Layout seen in the simulator; the
camera picture and the recorded video's way up are untested on a phone (landscapeRight = identity is the assumption).
Also: `RaceTimer.keeps` files any stopped race over 3 s, and STOP reports a video that failed to save.

Build 41: Video mode is the camera full-bleed with glass controls over it in both orientations (one camera view,
`ContentView` body; `landscapeBar` sideways). Sheets rotate freely; only the multi-race board and starter screen
are held upright (`mayTurn`). History thumbnails come from key frames via `ThumbMaker` (disk cache): exact 240 fps
frames per row are the suspected cause of a heat/freeze report. Review: pan when zoomed, sideways layout,
`FrameScrubber.moveStart`. Simulator UI tests live in `uitests/` (separate xcodegen project, drives the installed
app; `zsh runtest.sh Scen|Rot|Hist|Multi/testBoard|Multi/testReview|Voice`; app launch argument `-fakeCamera`
fakes a ready camera in the simulator). `simctl defaults write` does not reach the sandboxed app; see `reset.sh`.

Build 42: roster with groups (`Paddler`, `Roster` in `Labs.swift`). `UserDefaults` `roster` is still one line per
paddler; a group is a tab and a number after the name, so older lines load. `RosterView` edits, sorts (rewrites the
stored order), drags, and pastes a list; `NameFinishersView` filters its name grid by group. `docktimer://roster?d=`
(base64 of a pasted-style list) merges a roster in; `scripts/roster-qr.swift roster.txt out.png` makes the QR for
it. Bryan's list comes from Hydro Data Lab (`~/hydrodatalab`, team 5434) and lives in `~/.docktimer/roster.txt`:
never commit paddler names. Checked in the simulator (`uitests`, `zsh runtest.sh RosterT`); the QR scan is untested
on a phone.

Build 43: Labs > Course "Drive to a buoy" (`CourseView.driveTo`: distance, bearing, an arrow turned by
`LocationTracker.facing` = GPS course above 1.5 m/s, else compass heading), and "Load" also takes plain coordinates
from the clipboard (`Course.marks(fromCoordinates:)`, latitude first, one buoy per line). `LocationTracker` now holds
a better fix for 2 s, not 10. Seen in the simulator with a set location (`uitests`, `CourseT`; one run reported the
main thread busy for 30 s when the map first opened, the rerun passed); compass and arrow untested on a phone.

Build 44: Course takes a shared SARTopo/CalTopo link (`MapLink` in `Course.swift`: fetches
`https://<site>/api/v1/map/<id>/since/0`, lists the markers, the coach ticks the buoys; `Course.Mark.name`), buoys
are removed one at a time by swipe, Load reports by alert, and the map is its own view (`CourseMap`) that frames
the course. `CrashLog` (`DockTimerApp.swift`) catches exceptions and fatal signals to Caches, keeps the last 40
`CrashLog.note` lines, and shows the report on the next launch and in Labs; simulator launch arguments `-crashNow`
and `-trapNow` test it. Reason: Bryan reports the multi-race button crashes every time on his phone and the
simulator (`Multi/testBoard`) does not reproduce it. Add `CrashLog.note` calls near anything suspect.

Build 45: `Course.legs` (buoy to buoy, closed when 3 or more) drawn as a dotted yellow line on the map and in the
course camera (`addDashes`), with a pole and name over each buoy (`addLabel`) and leg lengths on the Course page.
The camera geometry was only rendered on the Mac with SceneKit (from 200 to 600 m the course is a thin band at
the horizon); never seen through ARKit on a phone.

Build 46: `CrashLog.watchForFreezes` (side thread; 5 s without the main thread answering writes `stall.txt` with
the last steps, reported on the next launch; `-freezeNow` tests it), more `CrashLog.note` lines (camera, listener,
sheets), and `ContentView.pauseCamera` stops the 240 fps preview while History or the link sheet covers it. Reason:
Bryan reports the screen freezing for up to a minute after tapping the top-right icons (link, multi-race) on his
phone; cause not found. Suspects, unproven: the preview layer taking the capture session on the main thread while
the session queue is busy, glass over live 240 fps video, heat.

Build 47: the course is drawn over the timer's Video screen (`CourseOnCamera` + `CourseSight` at the end of
`CourseCameraView.swift`; no ARKit, so the 240 fps camera is untouched). It projects each mark from GPS
(`LocationTracker`), CoreMotion attitude (`xTrueNorthZVertical`, 20 Hz) and `VideoRecorder.fieldOfView`, into the
aspect-fit picture rectangle; buoys out of view show as edge arrows. On when Labs is on, the course has marks and
`courseOnTimer` (switch on the Course page) is true. Assumptions never checked on a phone: the rotation matrix takes
(north, west, up) to device axes, and the landscape axis swap (`across`/`rise`). The simulator uses
`CourseSight.pretend` with launch argument `-sightBearing <degrees>` (`uitests` `SightT`), which only proves the
drawing is self-consistent. Eye height is a fixed 2 m. Not on the multi-race board.

Build 48: Labs > Game: reaction timer (`ReactionGame.swift`, project IDs ...43/44). `ReactionVoice` renders each
call word once with `AVSpeechSynthesizer.write`, trims the silence, and plays it through `AVAudioPlayerNode` at a
set host time, so the start word's onset is known (plus output latency); falls back to plain `speak` and says the
times are rougher. `ReactionGame` runs ten calls: taps from 100 ms after "go"/"up" count, earlier ones and taps on
no-start calls are false starts. Results in `Documents/reaction.json`; `ReactionProgress` charts them (Swift
Charts). `ReactionGameState.playing` stops Listen for Go and voice notes acting on the game's voice. Players
default to Bryan, Declyn, Lochlyn, Kannon, Whitney (`reactionPlayers`). Played in the simulator by `uitests`
`GameT`; sound, loudness and Bluetooth delay are unchecked on a phone.

Build 49: sharing the phone's sound, and Labs session recording. Bryan runs Voice Memos for an hour on the dock
and opening Dock Timer stopped it. `AudioShare` (top of `RaceSound.swift`) is now the only place the audio session
is set, always with `.mixWithOthers` (set at launch too), and both capture sessions have
`automaticallyConfiguresApplicationAudioSession = false`. Unproven on a phone whether Voice Memos now survives
(iOS may give the microphone to one app only), hence `SessionRecorder.swift` (project IDs ...45/46): one long sound
recording made by Dock Timer itself (Labs switch `labsSession`, a start/stop line on the timer header, Labs >
Recordings). Crash safety: `AVAudioRecorder` writes 10 s `.m4a` pieces to `Documents/Sessions/<id>/` (the next
piece starts before the last is stopped; `tape.json` is rewritten at each change), `sessionTapeLive` in
UserDefaults marks a running recording and `wake()` carries it on at the next launch. A kill loses only the piece
being written. `TapeTimeline` joins pieces (drops overlaps and holes) and maps race `startedAt` to a place in the
sound; review plays an `AVMutableComposition`; "Make one file to share" exports one `.m4a`. Checked in the
simulator (`uitests` `SessionT`: record, kill, pick up, review). Unchecked on a phone: two recorders overlapping at
a hand-over, running beside GoListener and RaceSound, an hour-long recording. Not done: recording while the app is
in the background (needs the audio background mode; a piece is closed on leaving and a new one starts on return).
Bryan tried build 49 on the dock (2026-12-17): Voice Memos kept running beside Dock Timer and the session
recording worked.

Build 50: finished session recordings go to the paired Mac with the videos (`TapeJoin.forMac`, `MacSender.Extra`):
`session_<date>_<id8>.m4a` (one joined file, made once in Caches/SessionsJoined) and a `.json` with the start time,
the stretches, and each race start as seconds into the sound plus the race's file stem. The receiver needed no
change. The join decodes and re-encodes (`TapeJoin.encode`, 64 kbit/s): a passthrough export added about 0.05 s
at every join, which would drift race marks by many seconds over an hour. Checked simulator-to-Mac.

Build 51: a race is filed in History at STOP. Before, a stopped race stayed only in `RaceTimer.current` (written to
`races.json`, but not in `history`) until Reset or the next START, so the last race of a day was missing from the
History list until the app was reopened; Bryan took that for a lost video (2026-12-18). Now `stop()` inserts it into
`history` and it stays on screen as `current` too: `update` changes both, `mirror()` after a direct change to
`current`, `reset()` only takes an accidental START-then-STOP back out, `deleteRaces` clears the screen if the
stopped race is deleted. Use `timer.everyRace` (each race once), never `current + history`. Checked in the
simulator (`uitests` `SaveT`). Also: the timer's own video review has a green "START next" pad beside Done
(`VideoReviewView.onStartNext`, a `TapPad`, so the touch's own timestamp starts the clock; `ContentView` closes the
review and calls `handleTap`; filming starts when the camera is back via `filmIfRacing`). Untested: the simulator has
no camera, so that review never opens there.

Build 52: (1) Review page: adjustments (Start, save, share) along the top, `bottomBar` with Done and "START next
race" along the bottom. START next no longer closes the review: the next race starts and films behind it
(`ContentView` calls `camera.startPreview()` then `handleTap`), the page keeps editing the race before, the bar shows
"Next race running" with the clock, and Done reads "Timer". Untested: the simulator has no camera so this review
never opens there (layout seen from History's review, `uitests` `LineT/testReviewLayout`); on a phone watch for heat
with 240 fps filming behind the review's decoding. (2) Start page: steps of 1 and 10 s and a typed amount, for a
START hit by accident. (3) Labs guide line (`Course.lineA/lineB`, Course page "A line you can drag"): `lineA` is
marked by GPS; on the Video screen `CourseOnCamera.lineDot` is a dot at the far end, dragged with
`SightProjector.water(at:)` (screen point back to a spot on the water, capped at 600 m at or above the horizon; the
reverse of `spot`, which was lifted out of the Canvas into `SightProjector`). Saved when the finger lifts; no dot
during a race. The course overlay now sits above the finish-line overlay so the dot gets touches. A guide only.
Checked in the simulator with the pretend compass (`uitests` `LineT/testLine`; launch argument `-testCourse` takes
a course share code), which proves only that drawing and dragging agree with each other: the same never-checked
assumptions as build 47 (rotation axes, landscape swap, 2 m eye height) apply, and from 2 m up everything beyond
about 50 m is squeezed into a thin band under the horizon, so far ends are coarse to place.

Build 53: on the sideways Video screen the notes box under the bar (voice notes, start notes, link lines) can be
dragged anywhere between the bar and the pad and stays there (`notesBoxX/Y` in UserDefaults, `landscapeBar(_:)`).
Bryan: it sat on the left, over the racers. Checked in the simulator (`uitests` `LineT/testNotesBox`).

Next (approved as a Labs experiment): propose finish times from the video after STOP (Photo finish already finds
boats on the line). Waiting on real race videos arriving in `~/DockTimerVideos` to tune it.

## Working with Bryan

- Messages are often dictated; restate a big feature in one plain sentence and get a yes before building it.
- Report in plain words: what changed, how to use it, what was and wasn't tested. End with what's waiting on him.
- Commit messages end with the agent's own attribution lines; never commit secrets.
