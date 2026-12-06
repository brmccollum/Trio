import XCTest

final class Multi: Base {
    let labs = ["-timerMode","Video","-fakeCamera","-labsOn","YES","-labsVoiceNotes","NO"]
    func alive(_ ctx: String) -> Bool {
        let ok = app.state == .runningForeground
        if !ok { XCTFail("APP NOT RUNNING after \(ctx): state \(app.state.rawValue)") }
        print("ALIVE \(ctx) \(ok)")
        return ok
    }
    func testReview() {
        for (o, nm) in [(UIDeviceOrientation.portrait,"P"),(.landscapeLeft,"L"),(.landscapeRight,"R")] {
            launch(["-timerMode","Video","-fakeCamera","-labsOn","NO","-labsVoiceNotes","NO","-labsMultiRace","NO"]); _ = rot(o)
            XCTAssertTrue(app.buttons["History"].waitForExistence(timeout: 5)); app.buttons["History"].tap(); sleep(2)
            shot("dbg-\(nm)-hist"); dump("dbg-\(nm)-hist")
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '4 finishers'")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 6), "no seeded row"); row.tap(); sleep(1)
            // second 4-finisher row is the portrait video; first is landscape video? try both
            app.navigationBars.buttons["Video"].firstMatch.tap(); sleep(3)
            shot("v-\(nm)-1-review"); dump("v-\(nm)-1-review")
            if !alive("review \(nm)") { continue }
            // close
            for lab in ["Done","Close"] where app.buttons[lab].exists { app.buttons[lab].tap(); break }
            sleep(1); shot("v-\(nm)-2-closed"); dump("v-\(nm)-2-closed")
        }
    }
    func testReviewSecond() {
        for (o, nm) in [(UIDeviceOrientation.portrait,"P"),(.landscapeLeft,"L")] {
            launch(["-timerMode","Video","-fakeCamera","-labsOn","NO","-labsVoiceNotes","NO","-labsMultiRace","NO"]); _ = rot(o)
            XCTAssertTrue(app.buttons["History"].waitForExistence(timeout: 5)); app.buttons["History"].tap(); sleep(2)
            let row = app.buttons.matching(NSPredicate(format: "label CONTAINS '4 finishers'")).element(boundBy: 1)
            XCTAssertTrue(row.waitForExistence(timeout: 6), "no seeded row"); row.tap(); sleep(1)
            app.navigationBars.buttons["Video"].firstMatch.tap(); sleep(3)
            shot("v2-\(nm)-1-review")
            _ = alive("review2 \(nm)")
        }
    }
    func testBoard() {
        for (o, nm) in [(UIDeviceOrientation.portrait,"P"),(.landscapeLeft,"L"),(.landscapeRight,"R")] {
            launch(labs); _ = rot(o)
            if app.buttons["Switch back to one race"].exists { print("NOTE started on board (persisted multi-race); going back"); app.buttons["Switch back to one race"].tap(); sleep(2) }
            shot("m-\(nm)-0-single"); dump("m-\(nm)-0-single")
            let g = app.buttons["Switch to several races at once"]
            XCTAssertTrue(g.exists, "\(nm) grid button missing")
            for i in 1...3 {
                g.tap(); sleep(2)
                if !alive("\(nm) to-board #\(i)") { return }
                if i == 1 { shot("m-\(nm)-1-board"); dump("m-\(nm)-1-board") }
                // find back button
                let back = app.buttons["Switch back to one race"]
                if back.exists { back.tap() } else { XCTFail("\(nm) no back-to-single button"); break }
                sleep(2)
                if !alive("\(nm) to-single #\(i)") { return }
                if i == 1 { shot("m-\(nm)-2-backsingle") }
            }
            // after a stopped race
            let w = app.windows.firstMatch.frame.width > app.windows.firstMatch.frame.height
            app.coordinate(withNormalizedOffset: w ? CGVector(dx: 0.5, dy: 0.92) : CGVector(dx: 0.5, dy: 0.82)).tap(); sleep(1)
            app.coordinate(withNormalizedOffset: w ? CGVector(dx: 0.5, dy: 0.92) : CGVector(dx: 0.5, dy: 0.82)).tap(); sleep(1)
            app.buttons["STOP"].tap(); sleep(1)
            shot("m-\(nm)-3-stopped")
            g.tap(); sleep(2)
            if !alive("\(nm) board-after-stopped") { return }
            shot("m-\(nm)-4-board-after-stopped")
            let back = app.buttons["Switch back to one race"]
            if back.exists { back.tap() }
            sleep(2); _ = alive("\(nm) back-after-stopped"); shot("m-\(nm)-5-back")
        }
    }
    func testLabsToggle() {
        launch(labs)
        XCTAssertTrue(app.buttons["History"].waitForExistence(timeout: 5)); app.buttons["History"].tap(); sleep(2)
        XCTAssertTrue(app.buttons["Labs"].waitForExistence(timeout: 5)); app.buttons["Labs"].tap(); sleep(1)
        shot("lt-1-labs"); dump("lt-1-labs")
        let sw = app.switches.matching(NSPredicate(format: "label CONTAINS 'Multi-race'")).firstMatch
        print("LT multirace switch exists \(sw.exists) value \(String(describing: sw.value))")
        for i in 1...4 {
            if sw.exists { sw.tap() } else { XCTFail("no multi-race switch"); break }
            sleep(2)
            if !alive("labs toggle #\(i)") { return }
            shot("lt-2-toggle\(i)")
        }
    }
}
