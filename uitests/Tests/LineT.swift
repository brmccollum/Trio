import XCTest

/// Labs guide line: a line started at a GPS spot, its far end dragged on the timer's Video screen.
/// (Simulator: pretend compass looking north, location set by simctl to the line's start.)
final class LineT: Base {
    func testLine() {
        // The course goes in as a share code: a launch argument holding bare JSON is read as a dictionary.
        launch(["-timerMode","Video","-fakeCamera","-labsOn","YES","-labsVoiceNotes","NO","-labsMultiRace","NO",
                "-courseOnTimer","YES","-sightBearing","0",
                "-testCourse","DTCOURSE1:" + Data(#"{"buoys":[],"lineA":{"latitude":47.3380,"longitude":-122.5850}}"#.utf8).base64EncodedString()])
        sleep(4)
        let dot = app.descendants(matching: .any)["lineDot"]
        XCTAssertTrue(dot.waitForExistence(timeout: 8), "no dot to drag")
        shot("l-1-waiting")
        // Drag the dot up and to the right, towards the horizon.
        let from = dot.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.47))
        from.press(forDuration: 0.2, thenDragTo: to); sleep(2)
        shot("l-2-dragged"); dump("l-2-dragged")
        XCTAssertTrue(dot.exists, "dot gone after the drag")
        // Drag again, nearer and to the left.
        dot.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.2, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.3, dy: 0.56))); sleep(2)
        shot("l-3-dragged-again")
        XCTAssertTrue(app.state == .runningForeground, "app died")
    }
    /// The review page from History: adjustments on top, Done along the bottom.
    func testReviewLayout() {
        for (o, nm) in [(UIDeviceOrientation.portrait,"P"),(.landscapeLeft,"L")] {
            launch(["-timerMode","Video","-fakeCamera","-labsOn","NO","-labsVoiceNotes","NO","-labsMultiRace","NO"]); _ = rot(o)
            XCTAssertTrue(app.buttons["History"].waitForExistence(timeout: 5)); app.buttons["History"].tap(); sleep(2)
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '4 finishers'")).firstMatch
            var n = 0
            while !row.exists && n < 8 { app.swipeUp(); n += 1 }
            XCTAssertTrue(row.exists, "no seeded row"); row.tap(); sleep(1)
            app.navigationBars.buttons["Video"].firstMatch.tap(); sleep(3)
            shot("r-\(nm)-review")
            XCTAssertTrue(app.buttons["reviewDone"].exists, "no Done at the bottom")
            app.buttons["reviewDone"].tap(); sleep(1)
        }
    }
    /// Sideways Video screen: the notes box under the bar can be dragged across and stays there.
    func testNotesBox() {
        let args = ["-timerMode","Video","-fakeCamera","-labsOn","YES","-labsVoiceNotes","YES","-labsMultiRace","NO",
                    "-courseOnTimer","NO","-notesBoxX","0","-notesBoxY","0"]
        launch(args); _ = rot(.landscapeLeft); sleep(2)
        let box = app.descendants(matching: .any).matching(identifier: "notesBox").firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 6), "no notes box")
        let before = box.frame
        shot("n-1-left")
        box.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .press(forDuration: 0.3, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.8, dy: 0.45))); sleep(1)
        let after = box.frame
        print("NOTE box \(before.origin) -> \(after.origin)")
        shot("n-2-dragged")
        XCTAssertTrue(after.minX > before.minX + 100, "the box did not move right")
    }
}
