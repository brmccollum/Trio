# Dock Timer

An iPhone stopwatch for timing sprint finishes. It is a standalone Xcode project.

## Using it

1. Hit the big green **START** pad on "go".
2. Tap the pad once per boat as it crosses the line. Every finger that lands is a split, so two fingers at once give two splits.
3. Tap **STOP** when the race is over.
4. **STOP** saves the race to **History** straight away. The pad turns back into **START (next race)** a moment later: one touch starts the next one. **Reset** clears the screen without starting another. In Video mode the review page that opens after STOP has **Done** and a green **START next race** button along the bottom. START next race starts the clock and the filming but leaves the review open, so you can keep fixing the race before; the bar shows the new race's clock, and **Timer** takes you back to tap its finishes. To take off a START hit by accident, tap **Start** at the top of the review: steps of 0.01, 0.1, 1 and 10 seconds, or type the amount.

**If the app closes mid-race** (a crash, a swipe away, even the phone restarting), open it again: the race picks up where it left off, with the clock running from the real start and every finish so far still there. The multi-race board does the same. A video being filmed at that moment is lost; filming starts again when the app reopens in Video mode. A race left more than 6 hours is not picked up.

**Race sound:** every race also records its sound, from START to STOP, as its own small file (not on the multi-race board yet). Videos and clips you save or share stay silent. Open the race in History to play or share the sound; it also goes to your Mac with the video. Turn it off in History > Video storage.

**After STOP in Video mode** the video review opens by itself once the video is saved, unless you have already started the next race.

**Stopwatch/Video mid-race:** you can switch either way while a race runs. Once filming has started it carries on behind the stopwatch until STOP; it never pauses.

**Names in video review:** with names in your Roster (or heard by voice notes), a row of names shows above the finishes in video review. Tap a name to put it on the chosen finish; it moves on to the next finish. A name stays with its time when you move a finish. Tap the green name again to clear it.

Swipe a split left to delete a stray tap. Races in History can be shared as text or deleted.

## Apple Watch tap pad

Dock Timer on your Apple Watch is a tap pad for the phone. It installs with the iPhone app (if it doesn't show up, open the Watch app on the iPhone and install Dock Timer under Available Apps).

1. Open Dock Timer on the watch. The whole screen is a green **START** pad: touch it on "go".
2. The pad turns orange: touch it once per boat. The watch taps your wrist each time.
3. Swipe left for **STOP**. The same page lists every finish in order, with names once the phone has them.
4. For the next race, swipe back to the pad and touch **START**. The stopped race goes to History on the phone and the new one begins.

The race is kept on the phone, in History, like any other. Each touch is timed on the watch the moment your finger lands and sent to the phone as a clock time, so a slow connection doesn't change the times. If the phone is out of reach, the taps are kept and sent when it is back. With the phone in Video mode and Dock Timer open on it, a START from the watch starts the filming. A race started on the phone shows on the watch too, so you can start on one and tap on the other. One race at a time for now (not the multi-race board). Keep Dock Timer on the watch face you are looking at: if the watch goes back to the clock, raise your wrist and open it again.

## Video mode

Flip the switch at the top from **Stopwatch** to **Video**. You can switch either way in the middle of a race: filming carries on behind the stopwatch, and a race started on the stopwatch is filmed from the moment you switch to Video. The camera fills the screen and the tap pad becomes see-through glass over it. Aim the camera straight down the finish line, then drag the two ends of the thin neon line onto your finish marks. The line stays put between races and is saved with each race's video.

1. **START** works as before, and also starts filming at the fastest rate the phone has (240 frames a second on most iPhones).
2. Tap the pad as boats cross, exactly as in Stopwatch mode.
3. **STOP** ends the race and the filming. The video is then cut down to the finishes: from 2.5 seconds before your first tap to 2.5 seconds after your last (so one boat is about 5 seconds). You can start the next race straight away; **Review** opens the finish video on the frame of your first tap, now or later from History.
4. Drag along the timeline (pink ticks are your finishes) to fly through the race, then step with **−1 / +1** (one frame, about 4 thousandths of a second) or **−10 / +10**, drag sideways on the picture to jog, or play at quarter speed. Pinch, or double-tap, to zoom in on the neon line.
5. When the bow is on the line, tap **Move #1 to this frame**. Tap the next finish along the bottom and repeat. **Add finish here** adds a boat you missed; press and hold a finish to delete it.

6. **Save ±2 s** saves the 2 seconds either side of the frame on screen to Photos as a quarter-speed slow-motion clip, with the race clock and the neon line drawn on every frame. Park on a finish first, then save. Press and hold the button to choose ±1, ±2 or ±3 seconds and ¼ or ⅛ speed. The share button sends the same clip (AirDrop, Messages, Files); press and hold it to send the whole race video instead (that one has no line). The first time, iPhone asks to let Dock Timer add to Photos (it never reads your photos).

The time shown on each frame is that frame's own capture time on the race clock, so a finish set from video is exact to the frame, whatever your tap reaction time was. Races with video show a camera icon in History and can be reviewed or shared from there. Videos stay on the phone, are left out of iCloud backups, and are deleted when you delete the race.

**Landscape:** turn the phone on its side and the screen turns with it. In Video mode the camera is the whole screen both ways up, with the controls as glass over it: the header on top when upright, one thin bar (mode, clock, History, STOP) when on its side, and the see-through tap pad along the bottom. Sideways, the race is filmed wide, which sees more of the course left to right. In Stopwatch mode the controls and finish list sit on the left and the tap pad fills the rest. Once a race starts, the screen stays the way it was at START until STOP. History and the video review turn too; sideways, the review shows the video full height with the controls down the right. The multi-race board and the starter screen stay upright. If the screen won't turn, check the iPhone's rotation lock in Control Centre.

**In the video review:** pinch or double-tap to zoom; zoomed in, drag to slide the picture around (zoomed out, a sideways drag steps through frames). Moving the start (Start button) moves every time and the clock on the frame; press the big Apply button to keep it.

**A race is never dropped:** any race that ran for more than 3 seconds goes into History, even with no finishes and no video. If a video could not be saved, the screen says so after STOP, with the free space left on the phone.

**Pictures in History:** a race with a video shows a small picture of its first finish. With several finishes the picture steps through them, about one a second, with the place number in the corner (first 8 finishes).

**History > Video storage** lists every race video, biggest first, with the space each uses. **Keep only the finishes from now on** (on by default) is the cut described above; a race stopped with no taps keeps its whole video so you can still find the finishes in it. Turn it off to keep whole races (roughly a gigabyte for a four-minute race). **Cut all videos down to the finishes** does the same cut to videos already on the phone, or tap **Cut** on one race; what is cut away is gone for good. Tap a race to open its video, for example to add finishes to one that has none so it can be cut. **Copy videos to Photos** (same screen, under Back up) puts a copy of each race video in the Photos app, dated when the race was; iCloud Photos or the Google Photos app then backs them up privately to your own account. Cut first so the copies are small. Each video is copied once. The **bin** beside a video (or a swipe left) deletes that video for good; the race keeps its times.

## Listen for Go (radio starts)

When the starter says "go" over the walkie-talkie, Dock Timer can hear it through the phone's microphone and start the clock at the instant the word began.

Listen for Go is in **Video** mode only.

1. Before the race, tap **Listen for Go** (next to History, in Video mode). It turns green and pulses with the sound it hears, and shows the last words it recognised. Wear the radio close to the phone.
2. When "go" comes over the radio, whenever the starter decides, the clock starts by itself, back-dated to the start of the word. Speech recognition takes a moment to notice the word; the clock doesn't wait for it.
3. If you tap START yourself as usual, it still listens for a few seconds and moves your start back to the "go". The screen then shows how late your tap was.
4. A box under the clock says where the start is: "Start is on the radio GO. Your tap was 0.25 s later", "Start is on your tap", or "Start set by hand".
5. **Hear & adjust start** opens the Start page, where everything about the start is changed: the radio sound as a waveform with green (where "go" began), orange (your tap) and pink (where the clock starts). **Start on the radio GO** and **Start on my tap** put the start on either, so you can always go back; or drag on the sound, or nudge by hundredths, and play it to check. **Apply** moves every time in the race (and its video). The same page opens from the race in History and from the **Start** button while reviewing finish video.

It also starts on **"start"**, and on **"up"** when it comes straight after "set" ("ready, set, up"). "Up" on its own is ignored, because it turns up in ordinary talk.

It stays on for every race until you turn it off. It only acts on a "go" before the race or in the first seconds after START, never once a boat has finished, so shouting "go!" mid-race does nothing. The first time, iPhone asks to allow the microphone and speech recognition. Recognition runs on the phone where the phone supports it.

## Starting from the start line (two phones)

A second phone at the start line can start your clock. Both phones need Dock Timer and mobile data or Wi-Fi.

1. On your (finish) phone, tap the link icon next to Stopwatch/Video, then **Show a link code**.
2. On the starter phone, tap the link icon, enter that six-letter code, and tap **Be the starter**. It becomes one big START button.
3. When both show a green dot ("linked"), the starter taps START the instant the race goes. Your clock starts by itself.
4. **False start: cancel** on the starter phone throws the race away on yours (if no one has finished yet).

**For you, Bryan: how the linked timers work.** There is one clock, and it lives on the finish phone. The starter phone is only a remote START button: it tells the finish phone "the race began at this exact moment", and the finish phone starts (or corrects) its own clock to that moment. All the finish taps, the video and History stay on the finish phone. The starter phone sees the finishes come in, but it does not time anything itself. If the link drops mid-race nothing is lost: the finish phone's clock is already running. If the link is down at the start, tap START by hand; a late message from the starter still corrects it.

The starter phone sends the exact moment its START was touched, not just "go". Both phones set their clocks from Apple's time server, so a message that takes half a second to arrive still starts your clock at the right instant. The status line shows how closely the two clocks agree. Messages go through ntfy.sh, a free relay, and carry only the link code and timestamps. If you also tap START by hand, the starter phone's time wins.

## Adjusting the start

Tapped START late on a radio "go", or early? After STOP, tap **Adjust start** under the clock (or in History, the clock-arrow button on a race), and add or take off the delay in hundredths. Every time in that race, and its video, moves by the same amount.

## Labs (beta)

Try-out features, kept apart from the main app: **History > Labs**. Turn on **Labs features on** first. They don't change a race unless you press a button that says so.

- **Tag videos with GPS and exact time:** each race keeps where it was timed and its start as an exact clock time (internet time, or the phone's clock if offline, and it says which). Race videos and saved clips carry standard location and creation-time tags plus the race details, so other platforms can read them.
- **Share for upload:** a race's video together with a results file (start time, every finish with its clock time, names, GPS spot, finish line).
- **Measure distance:** mark A, walk, mark B; distance by GPS with a give-or-take figure (usually a few metres in the open).
- **Course length from two phones:** with tagging on and a starter phone linked, the starter shares its GPS position; the race then shows the course length, start phone to finish phone, with a give-or-take figure.

### Multi-race link (Labs)

With Labs on, a small grid button sits at the top of the main screen: tap it to switch to the multi-race board, and tap the purple grid on the board to switch back (not while a race is running). The **Multi-race link** switch in Labs does the same thing. With it on, the main screen becomes a board for up to 4 races at once. Each race has its own tap pad, clock, last finish, undo, and **Hold to stop** (still a hold here, because the button sits on the tap pad). On one phone, tap **START**, then **Start another race** while races are still on the water. Hold **Hold to stop** on the race you want to end. Races with finishes go straight to History. A linked starter phone can also start the next race and see its finishes live, with a false-start cancel per race. In Video mode, one recording covers overlapping races, and each race gets its own short video cut from it. Turn the switch off to return to the normal screen.

### Start-line video (starter phone)

With **Film each start** on (under the starter's START), the starter phone's camera runs behind a see-through START button, always holding the last couple of seconds. Each START keeps 2 s before to 5 s after as a clip; the race's card then has **Start video**: jump to the START frame, step frame by frame, play at ¼ speed, or share. Clips stay on the starter phone (Documents/StartClips).

### Course: virtual lines and buoys (Labs)

**Labs > Course** shows a satellite map with your position. Place the start line (two ends), the finish line (two ends) and buoys, either by standing at the spot and tapping **here** or by tapping the map. It then shows live distances: behind or over the start line, metres to go to the finish, and the distance to each buoy, each with the GPS give-or-take. **Share this course** sends a code; whoever receives it copies the message and taps **Load a course from the clipboard** to see the same marks. GPS is a few metres off, so this is for setting up and lining up, not for judging starts or finishes.

**Buoys from a teammate's map:** on the Course page, paste a shared SARTopo or CalTopo link (like `sartopo.com/m/ABC123`) into **Buoys from a map link** and tap **Get the buoys from this map**. Tick which of the map's markers are buoys, then **Replace my buoys with these**. They keep the names from the map. Swipe a buoy in **Your buoys** to remove it. **Show the whole course** under the map brings every mark back into view.

**If the app closes by itself:** the next time it opens it says so and offers **Copy the report**; the report is also in History > Labs. Paste it to whoever looks after the app.

**The whole course at once:** with two or more buoys, a dotted yellow line joins them in order (and closes the loop with three or more) on the map and in **View course in camera**, where each buoy also gets a pole and its name. **Your buoys** lists each leg's length and one lap.

**A line you can drag:** on Labs > Course, stand where the line should start and tap **Start a line here**. Then on the timer's Video screen a blue line runs from that spot across the water; drag the blue dot at its far end to put it where you want (not during a race). It stays there as you move or turn the phone. It is a guide to look at only and changes no times; GPS and the compass put it a few metres off.

**The course on the timer:** in Video mode, with Labs on and buoys or lines on your course, the timer's camera shows them where they are: an orange pole on each buoy with its name and distance, the dotted yellow course between them, and the start and finish lines. A buoy that is out of the picture is listed at the left or right edge with an arrow for which way to turn. It is placed by GPS and the compass, so it is a guide a few metres off, and it is not saved into the race video. Turn it off with **Show the course on the timer's Video screen** on the Course page.

**Drive to a buoy:** with buoys on the course, pick one at the top of the Course page. It shows a big distance, the compass bearing, and an arrow to the buoy: up means straight ahead. Moving faster than a walk, "ahead" is the way the boat is going (GPS); standing still, it is the way the top of the phone points. **Coordinates from another map:** copy the buoys' GPS coordinates (decimal degrees, latitude first, one buoy per line, like `47.33914, -122.58457`) and tap **Load a course or coordinates from the clipboard**; they are added as buoys.

After placing marks, tap **View course in camera** on an AR-capable iPhone. Hold the phone steady while it aligns, then point it at the water to see the green start, pink finish and orange buoys. Tap **Realign** if you move to a different spot. GPS and compass errors can shift the marks by several metres, and the camera view estimates water level at 1.5 m below the phone when you align.

### Send videos to my Mac

Race videos can go straight from the phone to your own Mac, with no cloud in between.

1. On the Mac, in the Dock Timer folder: `bash scripts/mac-receiver/install.sh`. It starts a small receiver that runs whenever you are logged in, and opens a pairing code (a QR picture).
2. Point the iPhone's camera at the code and tap the Dock Timer banner. The phone says **Paired**. The first time it sends, iPhone asks to let Dock Timer use the local network: allow it.
3. From then on, whenever Dock Timer is open and the phone and Mac are on the same Wi-Fi, every race video the Mac doesn't have yet is sent, with a results file beside it (finishes, your taps as tapped, start, GPS if tagged). They land in `~/DockTimerVideos` on the Mac. **History > Send videos to my Mac** shows progress, and has **Send now** and **Unpair**.

The phone and the Mac find each other on the local network and talk over an encrypted link keyed by the pairing code, so only that phone and that Mac can talk to each other. Nothing is uploaded to the internet. The pairing code is a secret: don't share the picture. Videos stay on the phone too. `bash scripts/mac-receiver/install.sh --remove` stops and removes the receiver.

### Trying the two-phone link on a Mac

`bash scripts/two-phone-sim.sh` rebuilds and opens a simulated **Start phone** so you can use your iPhone as the finish phone. Add `--both` to also open a simulated **Finish phone** with Labs GPS tagging on. The simulated phones are set about 500 m apart. The script prints each installed build and walks you through linking the phones.

- **Photo finish** (video races): the picture under the neon line, frame after frame, laid side by side, so time runs left to right and each boat is a shape whose left edge is its bow reaching the line. Your finishes are marked in orange and the boats it found in green, lane by lane, ignoring brief flickers like paddle blades. Tap the picture to pick a moment and set a finish there. Covers 3 s before your first finish to 2 s after your last.
- **Game: reaction timer:** pick who is playing, tap the big pad to begin, then listen. The phone calls a start out loud ("ready... set... go", "ready, set, up", "ready, go" and so on) with uneven pauses, and you tap the moment you hear **GO** or **UP**. It shows your reaction in thousandths of a second. With **Hard** on it also repeats words, throws in "hold", "steady" and "no", and sometimes calls no start at all, where the right answer is to stay still. Tapping early is a false start; under a tenth of a second counts as a guess. Ten calls a game. **Progress** (top right) charts every start for that player, with fastest ever, the average of the last 20 against the first 20, and each day. Use the phone's own speaker: Bluetooth speakers and earbuds add a delay that makes times look slower.
- **Name the finishers:** pick a race, then tap names from the roster in finishing order; each fills the next unnamed finish. Share the named results as text.
- **Roster:** the paddlers' names, kept on the phone. Tap a name to change it or take it off. Tap the badge beside a name to give a group number (1 to 9). The arrows at the top right sort by first name, last name, or group; **Edit** lets you drag names into your own order. **Paste a list** adds many at once, one per line, with an optional group after a comma ("Ava Smith, 2"). In **Name the finishers**, group buttons above the names show one group at a time. A roster can also come in from a QR code made on the Mac (`scripts/roster-qr.swift`): scan it with the iPhone Camera and tap the Dock Timer link.
- **Session recording:** turn on **Session recording** in Labs. A line under the clock says **Record this session's sound**; tap it once and Dock Timer records one long sound file for the whole time on the dock, so you don't need another recording app running. It is saved every 10 seconds; if the app closes by itself, the recording carries on when you open it again and only the last few seconds are lost. Tap the red line to stop. Labs > **Recordings** plays a recording back on the phone, lists every race started during it (tap one to listen from five seconds before its start), and makes one file to share. With **Send videos to my Mac** set up, each finished recording also goes to the Mac as one sound file, with a small file beside it saying where each race starts. Recording pauses while Dock Timer is not on screen.
- **Voice notes:** turn on **Voice notes during a race** in Labs. While a race runs (Stopwatch or Video), the phone listens: say "race three" or "heat three" to title the race, say names from your Roster to list who is in it (a first name is enough unless two paddlers share it), "add" then a name for someone not on the roster, and "scratch" then a name to take one out. Close spellings count (the phone writing "Declan" still finds Declyn). Tap the microphone line, or Labs > **How to talk to it**, for a help page with your own names as examples and what the phone heard. The title and names show under the clock, in History, and first in **Name the finishers**. The names go onto the finish list in the order you say them (first name said, first finish), on the main screen, in History and in what you share; fix any that are wrong in video review or **Name the finishers**. On the multi-race board, what you say goes to the newest race and shows on its pad. A microphone line under the clock always says whether voice notes are on, listening, or blocked.
- **Your tap vs the video:** in video review, the chosen finish shows how late or early your tap was. Once you have moved 5 finishes, **Usual: 0.21 s late ›** jumps the video to where your usual miss says the finish is; it changes no times.
- **Timing stats:** how far your finish taps were from where you moved them in video review, and your START taps from the radio GO: average, middle value, spread. Finish stats count races recorded from this version on.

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
