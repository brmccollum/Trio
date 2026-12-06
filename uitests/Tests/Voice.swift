import XCTest

final class Voice: Base {
    func go(_ mode: String) {
        for (o, nm) in [(UIDeviceOrientation.portrait,"P"),(.landscapeLeft,"L"),(.landscapeRight,"R")] {
            launch(["-timerMode",mode,"-fakeCamera","-labsOn","YES","-labsVoiceNotes","YES"]); _ = rot(o)
            if app.buttons["Switch back to one race"].exists { app.buttons["Switch back to one race"].tap(); sleep(2) }
            shot("vn-\(mode)-\(nm)-1-idle"); dump("vn-\(mode)-\(nm)-1-idle")
            let w = o.isLandscape
            let v = w ? (mode == "Video" ? CGVector(dx: 0.5, dy: 0.92) : CGVector(dx: 0.72, dy: 0.5)) : CGVector(dx: 0.5, dy: 0.82)
            app.coordinate(withNormalizedOffset: v).tap(); sleep(1)
            shot("vn-\(mode)-\(nm)-2-running"); dump("vn-\(mode)-\(nm)-2-running")
            app.coordinate(withNormalizedOffset: v).tap(); usleep(500_000); app.coordinate(withNormalizedOffset: v).tap(); usleep(500_000)
            if app.buttons["STOP"].exists { app.buttons["STOP"].tap() } else { XCTFail("no STOP \(mode) \(nm)") }
            sleep(1); shot("vn-\(mode)-\(nm)-3-stopped")
            // link sheet
            if let b = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Link'")).allElementsBoundByIndex.first { b.tap(); sleep(1); shot("vn-\(mode)-\(nm)-4-linksheet"); dump("vn-\(mode)-\(nm)-4-linksheet") }
        }
    }
    func testVoiceStopwatch() { go("Stopwatch") }
    func testVoiceVideo() { go("Video") }
}
