import XCTest

final class Scen: Base {
    func padPoint(_ video: Bool, _ land: Bool) -> CGVector {
        if !land { return CGVector(dx: 0.5, dy: 0.82) }
        return video ? CGVector(dx: 0.5, dy: 0.92) : CGVector(dx: 0.72, dy: 0.5)
    }
    func clock() -> String {
        let p = NSPredicate(format: "label MATCHES %@", "\\d+:\\d\\d\\.\\d\\d")
        return app.staticTexts.matching(p).firstMatch.label
    }
    func pad(_ video: Bool, _ land: Bool) {
        let v = padPoint(video, land)
        app.coordinate(withNormalizedOffset: v).tap()
    }
    func run(_ mode: String, _ o: UIDeviceOrientation, _ tag: String, extra: [String] = []) {
        let video = mode == "Video"
        launch(["-timerMode", mode, "-fakeCamera", "-labsOn", "NO", "-labsVoiceNotes", "NO", "-labsMultiRace", "NO"] + extra)
        let t = rot(o)
        let land = o.isLandscape
        let n = "\(tag)-\(mode)-\(o == .portrait ? "P" : o == .landscapeLeft ? "L" : "R")"
        print("SETTLE \(n) \(t)")
        shot("\(n)-1-idle"); dump("\(n)-1-idle")
        pad(video, land); sleep(1)
        let c1 = clock(); usleep(700_000); let c2 = clock()
        print("CLOCK \(n) \(c1) -> \(c2)")
        shot("\(n)-2-running"); dump("\(n)-2-running")
        for _ in 0..<3 { usleep(700_000); pad(video, land) }
        usleep(500_000)
        shot("\(n)-3-after3taps"); dump("\(n)-3-after3taps")
        for lab in ["STOP", "Stop"] where app.buttons[lab].exists { app.buttons[lab].tap(); break }
        sleep(1)
        shot("\(n)-4-stopped"); dump("\(n)-4-stopped")
        sleep(2)
        pad(video, land); sleep(1)
        shot("\(n)-5-afterpad2"); dump("\(n)-5-afterpad2")
        for lab in ["STOP", "Stop"] where app.buttons[lab].exists { app.buttons[lab].tap(); break }
        sleep(1)
        shot("\(n)-6-stopped2")
        if app.buttons["Reset"].exists { app.buttons["Reset"].tap() }
        sleep(1)
        shot("\(n)-7-reset"); dump("\(n)-7-reset")
    }
    func testSW_P() { run("Stopwatch", .portrait, "s1") }
    func testSW_L() { run("Stopwatch", .landscapeLeft, "s1") }
    func testSW_R() { run("Stopwatch", .landscapeRight, "s1") }
    func testVD_P() { run("Video", .portrait, "s2") }
    func testVD_L() { run("Video", .landscapeLeft, "s2") }
    func testVD_R() { run("Video", .landscapeRight, "s2") }
}
