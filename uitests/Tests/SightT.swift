import XCTest

/// The course drawn over the timer's Video screen (simulator: pretend compass, -sightBearing degrees).
final class SightT: Base {
    func look(_ bearing: Int, _ o: UIDeviceOrientation, _ nm: String) {
        launch(["-timerMode","Video","-fakeCamera","-labsOn","YES","-labsVoiceNotes","NO","-labsMultiRace","NO",
                "-courseOnTimer","YES","-sightBearing","\(bearing)"])
        _ = rot(o); sleep(4)
        XCTAssertTrue(app.state == .runningForeground, "not running \(nm)")
        shot("s-\(nm)")
    }
    func testSight() {
        look(316, .portrait, "P-at-course")
        look(20, .portrait, "P-turned-away")
        look(316, .landscapeLeft, "L-at-course")
        look(316, .landscapeRight, "R-at-course")
    }
}
