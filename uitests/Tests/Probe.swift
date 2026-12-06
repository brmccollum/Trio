import XCTest

let OUT = "/private/tmp/claude-501/s/985691469281/scratchpad/uitest-out"
let BID = "com.example.DockTimer"

class Base: XCTestCase {
    var app: XCUIApplication!
    override func setUp() { continueAfterFailure = true }
    func launch(_ args: [String]) {
        app = XCUIApplication(bundleIdentifier: BID)
        app.launchArguments = args
        app.terminate()
        app.launch()
        sleep(1)
        if app.buttons["STOP"].exists { print("NOTE restored a running race at launch; stopping and resetting"); app.buttons["STOP"].tap(); sleep(1); if app.buttons["Reset"].exists { app.buttons["Reset"].tap(); sleep(1) } }
        else if app.buttons["Reset"].exists, app.buttons["Reset"].isEnabled { print("NOTE stopped race at launch; resetting"); app.buttons["Reset"].tap(); sleep(1) }
        _ = rot(.portrait)
    }
    var effLand: UIDeviceOrientation = .landscapeLeft
    func shot(_ name: String) {
        let s = XCUIScreen.main.screenshot()
        let isLand = app.windows.allElementsBoundByIndex.contains { $0.frame.width > $0.frame.height }
        var data = s.pngRepresentation
        print("SHOT \(name) isLand=\(isLand) \(app.windows.allElementsBoundByIndex.map{$0.frame})")
        let tag = isLand ? (effLand == .landscapeLeft ? "@L" : "@R") : ""
        try? data.write(to: URL(fileURLWithPath: "\(OUT)/\(name)\(tag).raw.png"))
    }
    func dump(_ name: String) {
        try? app.debugDescription.write(toFile: "\(OUT)/\(name).txt", atomically: true, encoding: .utf8)
    }
    func rot(_ o: UIDeviceOrientation) -> TimeInterval {
        let t = Date()
        let want = o.isLandscape
        func ok() -> Bool { let f = app.windows.firstMatch.frame; return (f.width > f.height) == want }
        XCUIDevice.shared.orientation = o
        var n = 0
        while n < 40 && !ok() { usleep(100_000); n += 1 }
        if !ok() {
            // retry by bouncing through another orientation
            XCUIDevice.shared.orientation = want ? .portrait : .landscapeLeft
            usleep(1_000_000)
            XCUIDevice.shared.orientation = o
            n = 0
            while n < 40 && !ok() { usleep(100_000); n += 1 }
            if !ok() { XCTFail("rotation to \(o.rawValue) never took effect; window \(app.windows.firstMatch.frame)") }
        }
        if ok() && want { effLand = o }
        let dt = Date().timeIntervalSince(t)
        usleep(800_000)
        return dt
    }
    func tapAt(_ x: CGFloat, _ y: CGFloat) {
        app.coordinate(withNormalizedOffset: CGVector(dx: x, dy: y)).tap()
    }
}

final class ProbeX: Base {
    func testDump() {
        launch(["-timerMode","Stopwatch"])
        shot("probe-portrait"); dump("probe-portrait")
        print("ROT landL", rot(.landscapeLeft))
        shot("probe-landL"); dump("probe-landL")
        print("ROT landR", rot(.landscapeRight))
        shot("probe-landR")
    }
}
