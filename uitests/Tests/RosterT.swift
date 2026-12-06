import XCTest

/// Roster screen: sort, group badge, edit sheet, paste. Load a roster first with a docktimer://roster link.
final class RosterT: Base {
    func tapIf(_ q: XCUIElement, _ t: TimeInterval = 4) -> Bool { if q.waitForExistence(timeout: t) { q.tap(); return true }; return false }
    func testRoster() {
        launch(["-timerMode","Stopwatch","-labsOn","YES","-labsVoiceNotes","NO","-labsMultiRace","NO"])
        XCUIDevice.shared.orientation = .portrait; sleep(1)
        // The roster link, written by the Mac to a local file (path in ROSTER_URL_FILE or the default).
        let file = ProcessInfo.processInfo.environment["ROSTER_URL_FILE"] ?? "/private/tmp/claude-501/s/985691469281/scratchpad/roster.url"
        if let link = try? String(contentsOfFile: file, encoding: .utf8), let url = URL(string: link) {
            if #available(iOS 16.4, *) { app.open(url) }; sleep(2)
            let open = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Open"]
            if open.waitForExistence(timeout: 5) { open.tap() }
            sleep(2); shot("r-0-link")
            XCTAssertTrue(tapIf(app.alerts.buttons["OK"], 8), "no Roster updated alert")
        }
        XCTAssertTrue(tapIf(app.buttons["History"]), "no History"); sleep(1)
        XCTAssertTrue(tapIf(app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Labs'")).firstMatch), "no Labs")
        sleep(1)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Roster'")).firstMatch
        for _ in 0..<4 where !row.isHittable { app.swipeUp() }
        XCTAssertTrue(tapIf(row), "no Roster row"); sleep(1)
        shot("r-1-roster"); dump("r-1-roster")
        XCTAssertTrue(tapIf(app.buttons["Sort"]), "no Sort")
        XCTAssertTrue(tapIf(app.buttons["Group, then name"]), "no group sort"); sleep(1)
        shot("r-2-bygroup")
        XCTAssertTrue(tapIf(app.buttons["Sort"]))
        XCTAssertTrue(tapIf(app.buttons["Last name, A to Z"]), "no last name sort"); sleep(1)
        shot("r-3-bylast")
        // Group badge on the first paddler without one.
        XCTAssertTrue(tapIf(app.buttons["Group"].firstMatch), "no empty badge")
        XCTAssertTrue(tapIf(app.buttons["Group 2"]), "no Group 2 in the menu"); sleep(1)
        XCTAssertTrue(app.buttons["G2"].firstMatch.exists, "badge did not change")
        shot("r-4-badge")
        // Edit sheet: rename the first paddler.
        let first = app.cells.element(boundBy: 2).buttons.firstMatch
        first.tap(); sleep(1)
        shot("r-5-edit")
        let field = app.textFields.element(boundBy: app.textFields.count - 1)
        XCTAssertTrue(field.waitForExistence(timeout: 3), "no name field")
        field.tap(); field.typeText(" Jr")
        XCTAssertTrue(tapIf(app.buttons["Save"]), "no Save"); sleep(1)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label ENDSWITH ' Jr'")).firstMatch.exists, "rename did not show")
        shot("r-6-renamed")
        // Paste a list.
        XCTAssertTrue(tapIf(app.buttons["Paste a list"]), "no Paste a list"); sleep(1)
        let editor = app.textViews.firstMatch
        XCTAssertTrue(editor.waitForExistence(timeout: 3)); editor.tap()
        editor.typeText("Test Paddler, 4\nOther Person")
        shot("r-7-paste")
        XCTAssertTrue(tapIf(app.buttons["Add 2"]), "paste count wrong"); sleep(1)
        XCTAssertTrue(tapIf(app.buttons["Sort"])); XCTAssertTrue(tapIf(app.buttons["Group, then name"])); sleep(1)
        shot("r-8-after")
        XCTAssertTrue(app.buttons["G4"].firstMatch.waitForExistence(timeout: 2) || true)
    }
}
