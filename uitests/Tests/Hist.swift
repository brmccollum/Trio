import XCTest

final class Hist: Base {
    let base = ["-timerMode","Video","-fakeCamera","-labsOn","NO","-labsVoiceNotes","NO","-labsMultiRace","NO"]
    func tapIf(_ q: XCUIElement, _ t: TimeInterval = 3) -> Bool { if q.waitForExistence(timeout: t) { q.tap(); return true }; return false }
    func go(_ o: UIDeviceOrientation, _ nm: String) {
        launch(base); _ = rot(o)
        XCTAssertTrue(tapIf(app.buttons["History"]), "\(nm) no History"); sleep(1)
        shot("h-\(nm)-1-history"); dump("h-\(nm)-1-history")
        // Video storage
        let vs = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Video storage'")).firstMatch
        XCTAssertTrue(tapIf(vs), "\(nm) no Video storage row"); sleep(1)
        shot("h-\(nm)-2-storage"); dump("h-\(nm)-2-storage")
        // back
        let back = app.navigationBars.buttons.element(boundBy: 0)
        if back.exists { back.tap() } else { XCTFail("\(nm) no back button in storage") }
        sleep(1); shot("h-\(nm)-3-back")
        // first race row
        let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '4 finishers'")).firstMatch
        XCTAssertTrue(tapIf(row), "\(nm) no seeded race row"); sleep(2)
        shot("h-\(nm)-4-detail"); dump("h-\(nm)-4-detail")
    }
    func testHistP() { go(.portrait, "P") }
    func testHistL() { go(.landscapeLeft, "L") }
    func testHistR() { go(.landscapeRight, "R") }
}
