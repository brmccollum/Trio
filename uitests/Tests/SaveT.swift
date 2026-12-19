import XCTest

/// A stopped race must be in History straight after STOP (not only after Reset or the next START),
/// once only, and still there after Reset and after the app is closed and reopened.
final class SaveT: Base {
    let args = ["-timerMode","Stopwatch","-labsOn","NO","-labsVoiceNotes","NO","-labsMultiRace","NO"]
    func tapIf(_ q: XCUIElement, _ t: TimeInterval = 3) -> Bool { if q.waitForExistence(timeout: t) { q.tap(); return true }; return false }
    /// How many History rows say this many finishers, and what the top row says.
    func rows(_ finishers: Int) -> (count: Int, top: String) {
        XCTAssertTrue(tapIf(app.buttons["History"]), "no History"); sleep(1)
        let all = app.buttons.matching(NSPredicate(format: "label CONTAINS 'finishers'"))
        let n = app.buttons.matching(NSPredicate(format: "label CONTAINS '\(finishers) finishers'")).count
        let top = all.firstMatch.exists ? all.firstMatch.label : ""
        if app.buttons["Done"].exists { app.buttons["Done"].tap() } else { app.swipeDown(velocity: .fast) }
        sleep(1)
        return (n, top)
    }
    func race(_ finishes: Int) {
        let pad = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        pad.tap(); sleep(2)
        for _ in 0..<finishes { pad.tap(); usleep(700_000) }
        XCTAssertTrue(tapIf(app.buttons["STOP"]), "no STOP"); sleep(2)
    }
    func testSave() {
        launch(args)
        let before5 = rows(5).count, before6 = rows(6).count
        race(5)
        var r = rows(5)
        print("NOTE after STOP: \(r.count) rows with 5 (was \(before5)), top: \(r.top)")
        XCTAssertEqual(r.count, before5 + 1, "the stopped race is not in History")
        XCTAssertTrue(r.top.contains("5 finishers"), "the stopped race is not the top row")
        XCTAssertTrue(tapIf(app.buttons["Reset"]), "no Reset"); sleep(1)
        r = rows(5)
        print("NOTE after Reset: \(r.count) rows with 5")
        XCTAssertEqual(r.count, before5 + 1, "Reset changed the count")
        // Stop a second race and close the app without Reset: it must still be there on reopening.
        race(6)
        app.terminate(); sleep(2)
        app = XCUIApplication(bundleIdentifier: BID); app.launchArguments = args; app.launch(); sleep(2)
        r = rows(6)
        print("NOTE after reopening: \(r.count) rows with 6 (was \(before6)), top: \(r.top)")
        XCTAssertEqual(r.count, before6 + 1, "a stopped race was lost when the app closed")
        XCTAssertTrue(r.top.contains("6 finishers"), "the reopened race is not the top row")
        // An accidental START then STOP is not kept.
        let pad = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.82))
        pad.tap(); sleep(1)
        XCTAssertTrue(tapIf(app.buttons["STOP"]), "no STOP 3"); sleep(2)
        XCTAssertTrue(tapIf(app.buttons["Reset"]), "no Reset 3"); sleep(1)
        r = rows(6)
        print("NOTE after a slip: top: \(r.top)")
        XCTAssertTrue(r.top.contains("6 finishers"), "an accidental start was filed")
    }
}
