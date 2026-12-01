# Dock Timer

An iPhone stopwatch for timing sprint finishes. It is a standalone Xcode project.

## Using it

1. Hit the big green **START** pad on "go".
2. Tap the pad once per boat as it crosses the line. Every finger that lands is a split, so two fingers at once give two splits.
3. Hold **Hold to STOP** when the race is over.
4. **Reset** saves the race to **History** and readies the next start.

Swipe a split left to delete a stray tap. Races in History can be shared as text or deleted.

## Building to TestFlight from the browser (no Mac)

This works the same way as the Loop and Trio browser builds and reuses the same Apple setup. It only works when this folder is the root of its own GitHub repository.

1. In the repository, open **Settings > Secrets and variables > Actions** and add the same six secrets you use for Trio: `TEAMID`, `FASTLANE_ISSUER_ID`, `FASTLANE_KEY_ID`, `FASTLANE_KEY`, `GH_PAT`, `MATCH_PASSWORD`. Your existing `Match-Secrets` repository is reused.
2. Open **Actions**, pick **Build Dock Timer**, and press **Run workflow**. The first run registers the bundle identifier `com.<TEAMID>.docktimer` and then stops at the build step, because the app does not exist in App Store Connect yet.
3. In App Store Connect, create a new app named Dock Timer and choose that bundle identifier.
4. Run **Build Dock Timer** again. The build appears in TestFlight a few minutes after it finishes.

## Building with Xcode

Open `DockTimer.xcodeproj` in Xcode 15 or later, pick your team under **Signing & Capabilities**, set your own bundle identifier, and press Run.

## How the timing works

- The pad reads raw touches and fires on finger-down, so nothing waits for a release or for a possible double tap.
- Each split uses the hardware timestamp of the touch, not the moment the app handled it.
- Splits are saved to disk as they happen.
- A paired Bluetooth keyboard also works: any key is a tap.
