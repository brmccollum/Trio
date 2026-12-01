# Handoff: Dock Timer

Written by a cloud Claude session for the Claude session on the owner's computer.

## What this is

An iPhone stopwatch for timing sprint kayak finishes: a large multi-touch tap pad that records a split per finger-down using the hardware touch timestamp, hold-to-stop, reset, and a saved race history. Usage and design notes are in `README.md`.

## State

- All code is in this folder. It has never been compiled or run; it was written on Linux with no Xcode. Expect to fix build errors on the first build.
- `DockTimer.xcodeproj/project.pbxproj` and the shared scheme were written by hand, so check that the project opens.
- `.github/workflows/build.yml` and `fastlane/` are modelled on the owner's `brmccollum/Trio` browser build. `Gemfile`, `Gemfile.lock` and `fastlane/Matchfile` are copied from it. The pipeline is also untested.
- Nothing is on GitHub. The cloud session could not create a repository (the GitHub App integration returns 403 on repository creation).

## What the owner wants

Get the app onto their iPhone through TestFlight, built on GitHub Actions the same way as their Trio fork, reusing the Apple developer setup they already have.

## Next steps

1. Create a GitHub repository `brmccollum/DockTimer` with this folder as its root, and push to `main`. The owner has approved creating it. Private gets limited free macOS runner minutes; public is unlimited.
2. If Xcode is installed here, build for a simulator first and fix any compile errors: `xcodebuild -project DockTimer.xcodeproj -scheme DockTimer -destination 'generic/platform=iOS Simulator' build`.
3. The owner adds the six secrets their Trio fork uses to the new repository: `TEAMID`, `FASTLANE_ISSUER_ID`, `FASTLANE_KEY_ID`, `FASTLANE_KEY`, `GH_PAT`, `MATCH_PASSWORD`. The existing `Match-Secrets` repository is reused.
4. Run the **Build Dock Timer** workflow. The first run registers bundle identifier `com.<TEAMID>.docktimer` and is expected to fail at the build step, because the app record does not exist yet.
5. The owner creates the app in App Store Connect with that bundle identifier, then the workflow is run again.

## Later ideas discussed

- Video finish-line capture (240 fps, timestamp per frame) for finishes closer than tapping can separate.
- Background audio recording so the owner can say each kid's name as they finish.
