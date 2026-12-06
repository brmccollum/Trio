import XCTest

final class Rot: Base {
    let base = ["-timerMode","Video","-fakeCamera","-labsOn","NO","-labsVoiceNotes","NO","-labsMultiRace","NO"]
    func frameDesc() -> String { let f = app.windows.firstMatch.frame; return "\(Int(f.width))x\(Int(f.height))" }
    func pad(_ v: CGVector) { app.coordinate(withNormalizedOffset: v).tap() }
    let padP = CGVector(dx: 0.5, dy: 0.82), padLV = CGVector(dx: 0.5, dy: 0.92)

    func testRapidIdle() {
        launch(base)
        let seq: [UIDeviceOrientation] = [.landscapeLeft,.landscapeRight,.portrait,.landscapeLeft,.portrait,.landscapeRight,.landscapeLeft,.portrait]
        var i = 0
        for o in seq {
            let t0 = Date()
            XCUIDevice.shared.orientation = o
            usleep(150_000)
            i += 1
            print("RAPID step \(i) set \(o.rawValue) frame \(frameDesc()) after \(Date().timeIntervalSince(t0))")
        }
        sleep(2)
        print("RAPID final frame \(frameDesc())")
        shot("r1-rapid-final-P"); dump("r1-rapid-final")
        // each orientation: settle time
        for (o, nm) in [(UIDeviceOrientation.landscapeLeft,"L"),(.portrait,"P"),(.landscapeRight,"R"),(.portrait,"P2")] {
            let dt = rot(o); print("SETTLE idle->\(nm) \(dt)")
            shot("r1-idle-\(nm)")
        }
    }

    // start upright then rotate; start sideways then rotate; stop then rotate
    func testRotateDuringRace() {
        launch(base)
        pad(padP); sleep(1)
        shot("r2-1-startedP-P")
        for (o, nm) in [(UIDeviceOrientation.landscapeLeft,"L"),(.landscapeRight,"R"),(.portrait,"P")] {
            let dt = rot(o)
            print("RACEROT upright-start -> \(nm) settled \(dt) frame \(frameDesc())")
            shot("r2-2-upstart-rotated-\(nm)")
        }
        app.buttons["STOP"].tap(); sleep(1)
        shot("r2-3-stopped-P"); dump("r2-3-stopped")
        for (o, nm) in [(UIDeviceOrientation.landscapeLeft,"L"),(.portrait,"P"),(.landscapeRight,"R")] {
            let dt = rot(o)
            print("RACEROT after-stop -> \(nm) settled \(dt) frame \(frameDesc())")
            shot("r2-4-afterstop-\(nm)")
        }
        app.buttons["Reset"].tap(); sleep(1)
        print("RACEROT after reset frame \(frameDesc())")
        shot("r2-5-reset-R")
        _ = rot(.portrait)
        shot("r2-5-reset-P")
        // sideways start
        _ = rot(.landscapeLeft)
        pad(padLV); sleep(1)
        shot("r2-6-startedL-L")
        for (o, nm) in [(UIDeviceOrientation.portrait,"P"),(.landscapeRight,"R"),(.landscapeLeft,"L")] {
            let dt = rot(o)
            print("RACEROT side-start -> \(nm) settled \(dt) frame \(frameDesc())")
            shot("r2-7-sidestart-rotated-\(nm)")
        }
        if app.buttons["STOP"].waitForExistence(timeout: 3) { app.buttons["STOP"].tap() } else { XCTFail("no STOP after sideways start") }
        sleep(1); shot("r2-8-stoppedL-L")
        _ = rot(.portrait); shot("r2-9-stopped-P")
    }

    // rotation while Stopwatch race running
    func testRotateDuringRaceStopwatch() {
        launch(["-timerMode","Stopwatch","-labsOn","NO","-labsVoiceNotes","NO","-labsMultiRace","NO"])
        pad(padP); sleep(1)
        for (o, nm) in [(UIDeviceOrientation.landscapeLeft,"L"),(.portrait,"P")] {
            let dt = rot(o)
            print("SWROT upright-start -> \(nm) settled \(dt) frame \(frameDesc())")
            shot("r3-upstart-rotated-\(nm)")
        }
        app.buttons["STOP"].tap(); sleep(1)
        let dt = rot(.landscapeRight); print("SWROT after-stop -> R \(dt)"); shot("r3-afterstop-R")
    }

    func openHistory(_ nm: String) {
        let b = app.buttons["History"]
        XCTAssertTrue(b.waitForExistence(timeout: 3), "History button missing \(nm)")
        b.tap(); sleep(1)
        shot("h-\(nm)-1-history"); dump("h-\(nm)-1-history")
    }
    func testHistory() {
        for (o, nm) in [(UIDeviceOrientation.portrait,"P"),(.landscapeLeft,"L"),(.landscapeRight,"R")] {
            launch(base); _ = rot(o)
            openHistory(nm)
        }
    }
}
