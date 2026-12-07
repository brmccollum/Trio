import XCTest

/// Course screen: get buoys from a shared map link (needs the internet), pick them, drive-to panel.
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
        // Empty box, nothing useful on the clipboard: a clear message.
        let field = app.textFields.firstMatch
        for _ in 0..<3 where !field.isHittable { app.swipeUp() }
        XCTAssertTrue(field.waitForExistence(timeout: 4), "no link box")
        field.tap(); field.typeText("https://sartopo.com/m/\(ProcessInfo.processInfo.environment["MAP_ID"] ?? "H1D9LBM")\n")
        XCTAssertTrue(app.staticTexts["Pick the buoys"].waitForExistence(timeout: 25), "no pick sheet")
        sleep(1); shot("c-1-pick"); dump("c-1-pick")
        let replace = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Replace my buoys'")).firstMatch
        XCTAssertTrue(tapIf(replace), "no Replace"); sleep(2)
        shot("c-2-after")
        for _ in 0..<3 { app.swipeDown() }
        sleep(2); shot("c-3-top"); dump("c-3-top")
        XCTAssertTrue(tapIf(app.buttons["Show the whole course"]), "no Show the whole course"); sleep(4)
        shot("c-4-whole")
    }
}
