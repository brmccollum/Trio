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
- Video: `VideoRecorder.swift` (240 fps, frame times on the touch clock), `VideoReviewView.swift`, `ClipExporter.swift`.
- Start: `StartLink.swift` (two-phone link via ntfy.sh + SNTP shared clock; starter screen), `GoListener.swift` +
  `OnsetFinder.swift` (hear "go" on the radio), Start page = `AdjustStartView` in `HistoryView.swift`.
- Labs (History > Labs, behind a "Labs features on" switch): `Labs.swift`, `LabsData.swift` (GPS/time tags, upload,
  distance), `LineScan.swift` (photo finish), `MultiRace.swift` (up to 4 races at once), `StartCam.swift` (starter
  films 2 s before to 5 s after each START), `CourseView.swift` (virtual lines and buoys on a map).

## Open work (from Bryan's testing, 2026-12-02)

1. **Crash: Labs > Course freezes then crashes.** Very likely infinite recursion: `Course` is `Codable` *and*
   `RawRepresentable` (RawValue String), and its `rawValue` calls `JSONEncoder().encode(self)`. Swift's default
   `Encodable` for String-backed `RawRepresentable` encodes via `rawValue`, so encode → rawValue → encode → …
   Fix: give `Course` explicit `encode(to:)`/`init(from:)` (keyed), or encode a separate plain struct.
   (`FinishLine` is safe: its rawValue is a hand-built string.) Check the fix by encoding/decoding a Course in a test.
2. **Multi-race start "had some issues"** when Bryan tried it with only one phone (details not captured; ask him or
   test: Labs > Multi-race link on, no starter linked, START by hand, then more races). With no starter, the board
   only starts a race when no race is running; there is no way to add a second race by hand. Probably needs a
   "+ start another race" control, and checks of the grid/stop flow.
3. **Simulator start phone didn't show the current build.** The simulators were shut down to relieve the Mac;
   rerun `bash scripts/two-phone-sim.sh` (it rebuilds and reinstalls). Make the script print the app's build so
   it's clear which version is running.
4. **Next feature (approved as an experiment): camera/AR view of the virtual course.** Hold up the phone and see the
   start line, finish line and buoys from `Course` drawn over the water (ARKit world tracking with
   `.gravityAndHeading`, marks placed from GPS offsets). Expect metres of error from compass + GPS; label it as
   approximate. Put it in Labs under Course.

## Working with Bryan

- Messages are often dictated; restate a big feature in one plain sentence and get a yes before building it.
- Report in plain words: what changed, how to use it, what was and wasn't tested. End with what's waiting on him.
- Commit messages end with the agent's own attribution lines; never commit secrets.
