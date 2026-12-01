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

## Ready · Set · Go

Before a race, the purple **Ready · Set · Go** button (next to History) has the phone call the start itself: it says "Ready", then "Set", waits a random 1.5 to 3 seconds so nobody can anticipate it, then sounds a horn. The clock starts on the exact instant the horn plays (in Video mode, filming starts too), so there's no reaction time in the start at all. Use it out loud, or hold the phone to a walkie-talkie. It plays even with the silent switch on; turn the volume up. Tap the button again to stop the sequence before the horn.

The starter phone has the same button under its START; the horn sounds at the start line and that exact instant goes to the finish phone.

## Starting from the start line (two phones)

A second phone at the start line can start your clock. Both phones need Dock Timer and mobile data or Wi-Fi.

1. On your (finish) phone, tap the link icon next to Stopwatch/Video, then **Show a link code**.
2. On the starter phone, tap the link icon, enter that six-letter code, and tap **Be the starter**. It becomes one big START button.
3. When both show a green dot ("linked"), the starter taps START the instant the race goes. Your clock starts by itself.
4. **False start: cancel** on the starter phone throws the race away on yours (if no one has finished yet).

The starter phone sends the exact moment its START was touched, not just "go". Both phones set their clocks from Apple's time server, so a message that takes half a second to arrive still starts your clock at the right instant. The status line shows how closely the two clocks agree. Messages go through ntfy.sh, a free relay, and carry only the link code and timestamps. If you also tap START by hand, the starter phone's time wins.

## Adjusting the start

Tapped START late on a radio "go", or early? After STOP, tap **Adjust start** under the clock (or in History, the clock-arrow button on a race), and add or take off the delay in hundredths. Every time in that race, and its video, moves by the same amount.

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
