import XCTest

/// Labs > Game: plays a reaction game by tapping at fixed moments, then opens Progress.
final class GameT: Base {
    func tapIf(_ q: XCUIElement, _ t: TimeInterval = 4) -> Bool { if q.waitForExistence(timeout: t) { q.tap(); return true }; return false }
    func testGame() {
        launch(["-timerMode","Stopwatch","-labsOn","YES","-labsVoiceNotes","NO","-labsMultiRace","NO"])
        XCTAssertTrue(tapIf(app.buttons["History"]), "no History"); sleep(1)
        XCTAssertTrue(tapIf(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Labs'")).firstMatch), "no Labs"); sleep(1)
        XCTAssertTrue(tapIf(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Game'")).firstMatch), "no Game row"); sleep(1)
        shot("g-1-home")
        XCTAssertTrue(tapIf(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Bryan'")).firstMatch), "no Bryan"); sleep(1)
        XCTAssertTrue(app.staticTexts["TAP TO BEGIN"].waitForExistence(timeout: 40), "voice never got ready")
        shot("g-2-ready"); dump("g-2-ready")
        let pad = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.6))
        pad.tap()
        // Tap every 4.5 s for a while: some will be hits, some false starts, some rounds held or missed.
        for i in 0..<16 {
            Thread.sleep(forTimeInterval: 4.5); pad.tap(); Thread.sleep(forTimeInterval: 0.4)
            if i % 4 == 0 { shot("g-3-play\(i)") }
            XCTAssertTrue(app.state == .runningForeground, "app died")
        }
        shot("g-4-late")
        XCTAssertTrue(tapIf(app.buttons["Progress"]), "no Progress"); sleep(2)
        shot("g-5-progress"); dump("g-5-progress")
    }
}
