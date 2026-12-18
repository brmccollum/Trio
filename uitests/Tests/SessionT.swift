import XCTest

/// Labs > Session sound: start a recording, run a race, kill the app mid-recording (as a crash would),
/// reopen, see it pick up, stop, then review it.
final class SessionT: Base {
    func tapIf(_ q: XCUIElement, _ t: TimeInterval = 4) -> Bool { if q.waitForExistence(timeout: t) { q.tap(); return true }; return false }
    func testSession() {
        let args = ["-timerMode","Stopwatch","-labsOn","YES","-labsSession","YES","-labsVoiceNotes","NO","-labsMultiRace","NO"]
        launch(args)
        if app.buttons["sessionStop"].exists { app.buttons["sessionStop"].tap(); _ = tapIf(app.buttons["Stop recording"]) }
        XCTAssertTrue(tapIf(app.buttons["sessionStart"]), "no start line"); sleep(2)
        XCTAssertTrue(app.buttons["sessionStop"].waitForExistence(timeout: 5), "recording did not start")
        shot("s-1-recording")
        sleep(6)
        // A race, so the recording has a start to mark.
        let pad = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        pad.tap(); sleep(5); pad.tap(); sleep(1)
        shot("s-2-race")
        _ = tapIf(app.buttons["STOP"]); sleep(1)
        sleep(14)   // past one 20 s piece, into the next
        app.terminate()   // no goodbye: the piece being written is cut off
        sleep(3)
        app = XCUIApplication(bundleIdentifier: BID)
        app.launchArguments = args
        app.launch(); sleep(2)
        XCTAssertTrue(app.buttons["sessionStop"].waitForExistence(timeout: 5), "did not pick up after the kill")
        shot("s-3-pickedup"); dump("s-3-pickedup")
        sleep(8)
        app.buttons["sessionStop"].tap()
        XCTAssertTrue(tapIf(app.buttons["Stop recording"]), "no stop confirm"); sleep(1)
        XCTAssertTrue(app.buttons["sessionStart"].waitForExistence(timeout: 5), "did not stop")
        if app.buttons["Reset"].exists, app.buttons["Reset"].isEnabled { app.buttons["Reset"].tap(); sleep(1) }
        XCTAssertTrue(tapIf(app.buttons["History"]), "no History"); sleep(1)
        XCTAssertTrue(tapIf(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Labs'")).firstMatch), "no Labs"); sleep(1)
        shot("s-4-labs")
        let rec = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Recordings'")).firstMatch
        var n = 0
        while !rec.exists && n < 6 { app.swipeUp(); n += 1 }
        XCTAssertTrue(tapIf(rec), "no Recordings row"); sleep(1)
        shot("s-5-list"); dump("s-5-list")
        app.cells.firstMatch.tap(); sleep(3)
        shot("s-6-review"); dump("s-6-review")
        XCTAssertTrue(tapIf(app.buttons["sessionPlay"]), "no play"); sleep(4)
        shot("s-7-playing")
        let flag = app.buttons.matching(NSPredicate(format: "label CONTAINS 'at' OR label CONTAINS 'AM' OR label CONTAINS 'PM'")).firstMatch
        if flag.exists { flag.tap(); sleep(2); shot("s-8-mark") } else { print("NOTE no race mark row") }
        XCTAssertTrue(app.state == .runningForeground, "app died")
    }
    /// Presses "Open" on the simulator's "Open in Dock Timer?" question (after `simctl openurl`).
    func testOpen() {
        let board = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        XCTAssertTrue(tapIf(board.buttons["Open"], 8), "no Open button")
        sleep(40)
        let allow = board.buttons["Allow"]
        if allow.exists { allow.tap(); sleep(30) }
    }
}
