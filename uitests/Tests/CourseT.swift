import XCTest

/// Course screen: load buoys from the clipboard (put a course code or coordinates there first with simctl pbcopy).
final class CourseT: Base {
    func tapIf(_ q: XCUIElement, _ t: TimeInterval = 4) -> Bool { if q.waitForExistence(timeout: t) { q.tap(); return true }; return false }
    func testCourse() {
        launch(["-timerMode","Stopwatch","-labsOn","YES","-labsVoiceNotes","NO","-labsMultiRace","NO"])
        XCTAssertTrue(tapIf(app.buttons["History"]), "no History"); sleep(1)
        XCTAssertTrue(tapIf(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Labs'")).firstMatch), "no Labs"); sleep(1)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Course'")).firstMatch
        for _ in 0..<5 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(tapIf(row), "no Course row"); sleep(2)
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow While Using App"]
        if allow.waitForExistence(timeout: 3) { allow.tap() }
        let load = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Load a course'")).firstMatch
        for _ in 0..<5 where !load.isHittable { app.swipeUp() }
        XCTAssertTrue(tapIf(load), "no Load button"); sleep(1)
        let paste = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Paste"]
        if paste.waitForExistence(timeout: 3) { paste.tap() }
        sleep(1); shot("c-1-loaded")
        for _ in 0..<4 { app.swipeDown() }
        sleep(3); shot("c-2-top"); dump("c-2-top")
        XCTAssertTrue(app.buttons["Buoy 3"].waitForExistence(timeout: 3), "no buoy picker")
        app.buttons["Buoy 3"].tap(); sleep(1); shot("c-3-buoy3")
    }
}
