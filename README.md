# Dock Timer

An iPhone stopwatch for timing sprint finishes. It is a standalone Xcode project.

## Using it

1. Hit the big green **START** pad on "go".
2. Tap the pad once per boat as it crosses the line. Every finger that lands is a split, so two fingers at once give two splits.
3. Hold **Hold to STOP** when the race is over.
4. **Reset** saves the race to **History** and readies the next start.

Swipe a split left to delete a stray tap. Races in History can be shared as text or deleted.

## Video mode

Flip the switch at the top from **Stopwatch** to **Video** (only while the clock is stopped). The camera fills the screen and the tap pad becomes see-through glass over it. Aim the camera straight down the finish line, then drag the two ends of the thin neon line onto your finish marks. The line stays put between races and is saved with each race's video.

1. **START** works as before, and also starts filming at the fastest rate the phone has (240 frames a second on most iPhones).
2. Tap the pad as boats cross, exactly as in Stopwatch mode.
3. **Hold to STOP** ends the race and the filming, then opens the finish video on the frame of your first tap.
4. Drag along the timeline (pink ticks are your finishes) to fly through the race, then step with **−1 / +1** (one frame, about 4 thousandths of a second) or **−10 / +10**, drag sideways on the picture to jog, or play at quarter speed. Pinch, or double-tap, to zoom in on the neon line.
5. When the bow is on the line, tap **Move #1 to this frame**. Tap the next finish along the bottom and repeat. **Add finish here** adds a boat you missed; press and hold a finish to delete it.

6. **Save ±2 s** saves the 2 seconds either side of the frame on screen to Photos as a quarter-speed slow-motion clip, with the race clock and the neon line drawn on every frame. Park on a finish first, then save. Press and hold the button to choose ±1, ±2 or ±3 seconds and ¼ or ⅛ speed. The share button sends the same clip (AirDrop, Messages, Files); press and hold it to send the whole race video instead (that one has no line). The first time, iPhone asks to let Dock Timer add to Photos (it never reads your photos).

The time shown on each frame is that frame's own capture time on the race clock, so a finish set from video is exact to the frame, whatever your tap reaction time was. Races with video show a camera icon in History and can be reviewed or shared from there. Videos are large (roughly a gigabyte for a four-minute race), stay on the phone, are left out of iCloud backups, and are deleted when you delete the race.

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
