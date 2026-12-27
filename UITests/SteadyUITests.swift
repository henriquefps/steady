import XCTest

/// The app as its owner uses it, on a generated card that `scripts/ui-check.sh` plugs in while the first test waits for it.
/// The script checks the exported files and that the card did not change.
@MainActor
final class SteadyUITests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    private func launch(savingIn folder: String) throws {
        let work = try XCTUnwrap(ProcessInfo.processInfo.environment["STEADY_UI_WORK"], "run it with scripts/ui-check.sh")
        app.launchEnvironment = ["STEADY_STORE": "\(work)/store-\(folder)", "STEADY_TO": "\(work)/\(folder)", "STEADY_SIZE": "1100x740", "STEADY_MUTED": "yes"]
        app.launchArguments = ["-AppleLanguages", "(en-US)", "-AppleLocale", "en_US", "-ApplePersistenceIgnoreState", "YES"]
        app.launch()
    }

    private func clip(_ number: Int) -> XCUIElement { app.checkBoxes["C000\(number)"] }
    private var export: XCUIElement { app.buttons["export"] }
    private func expect(_ element: XCUIElement, _ condition: String, within seconds: Double = 10, line: UInt = #line) {
        let wait = XCTNSPredicateExpectation(predicate: NSPredicate(format: condition), object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [wait], timeout: seconds), .completed, "\(element) \(condition)", line: line)
    }

    private func text(_ element: XCUIElement) -> String { "\(element.value ?? "")" }

    /// Clips C0001 to C0004; the grid shows the newest, C0004, first.
    func test1ConnectSelectExportAndFollowTheQueue() throws {
        try launch(savingIn: "out")
        XCTAssert(app.staticTexts["Connect a camera"].waitForExistence(timeout: 10))
        XCTAssert(clip(4).waitForExistence(timeout: 120), "the card did not appear by itself")

        clip(4).click()
        expect(export, "label == 'Export 1 clip'")
        XCUIElement.perform(withKeyModifiers: .shift) { clip(2).click() }
        expect(export, "label == 'Export 3 clips'")
        XCUIElement.perform(withKeyModifiers: .command) { clip(3).click() }
        expect(export, "label == 'Export 2 clips'")
        app.typeKey(.escape, modifierFlags: [])
        expect(export, "exists == false")
        clip(4).click()
        expect(export, "label == 'Export 1 clip'")
        // A click beside the clips clears the selection, and the next click selects again.
        clip(4).coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 40, dy: -8)).click()
        expect(export, "exists == false")
        clip(3).click()
        expect(export, "label == 'Export 1 clip'")
        app.typeKey(.escape, modifierFlags: [])
        expect(export, "exists == false")
        app.typeKey(.rightArrow, modifierFlags: [])
        expect(export, "label == 'Export 1 clip'")
        app.typeKey("a", modifierFlags: .command)
        expect(export, "label == 'Export 4 clips'")
        // From the margin before the first clip into the second.
        let corner = clip(4).coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: -8, dy: -6))
        corner.press(forDuration: 0.2, thenDragTo: clip(3).coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)))
        expect(export, "label == 'Export 2 clips'")
        // The checkbox adds a clip without a modifier key.
        clip(2).coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 1)).withOffset(CGVector(dx: 8, dy: -34)).click()
        expect(export, "label == 'Export 3 clips'")

        // The generated clips have no real motion data. Without Gyroflow the switch is not there.
        let stabilize = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Stabilize'")).firstMatch
        if stabilize.exists { stabilize.click() }
        export.click()
        XCTAssert(app.descendants(matching: .any)["row-C0004"].waitForExistence(timeout: 10))
        // The queue goes on with the window closed.
        app.typeKey("w", modifierFlags: .command)
        expect(app.windows.firstMatch, "exists == false")
        sleep(5)
        app.typeKey("0", modifierFlags: .command)
        let done = app.buttons.matching(NSPredicate(format: "label == 'Show in Finder'"))
        XCTAssert(done.element(boundBy: 2).waitForExistence(timeout: 240), "three clips done")

        app.outlines.staticTexts["ZV-E10"].click()
        expect(clip(4), "label ENDSWITH 'Exported'")
        XCTAssertFalse(clip(1).label.hasSuffix("Exported"))

        clip(1).doubleClick()
        let back = app.toolbars.buttons["Clips"]
        XCTAssert(back.waitForExistence(timeout: 10))
        app.typeKey(.escape, modifierFlags: [])
        expect(back, "exists == false")
        // The keyboard is with the clips again, and the clip that was open is still selected.
        expect(clip(1), "value == 1")
        app.typeKey(.leftArrow, modifierFlags: [])
        expect(clip(2), "value == 1")
        expect(clip(1), "value == 0")
        app.typeKey(.escape, modifierFlags: [])
        expect(export, "exists == false")
        app.typeKey("1", modifierFlags: .command)
        XCTAssert(clip(1).isHittable)

        // A range must not start from the place a clip had in a longer list: here the last of four, now the only one.
        clip(1).click()
        app.toolbars.radioButtons["New"].click()
        expect(clip(4), "exists == false")
        XCUIElement.perform(withKeyModifiers: .shift) { clip(1).click() }
        expect(export, "label == 'Export 1 clip'")
        XCTAssertEqual(app.state, .runningForeground)
    }

    /// C0003 has 5 s, C0002 8 s and C0001 3 s. The first is trimmed and exported with the second, which was only looked at.
    func test2TrimClipsOneAfterAnotherAndExport() throws {
        try launch(savingIn: "cut")
        XCTAssert(clip(3).waitForExistence(timeout: 30))
        let kept = app.staticTexts["kept"], start = app.descendants(matching: .any)["cut-start"], end = app.descendants(matching: .any)["cut-end"]
        clip(3).doubleClick()
        XCTAssert(kept.waitForExistence(timeout: 10))
        expect(app.descendants(matching: .any)["picture"], "exists == true")
        drag(start, by: 150)
        XCTAssertNotEqual(text(kept), "0:05.0 of 0:05.0")
        // After a drag the arrow keys still go through the clips.
        let first = text(kept)
        app.typeKey(.rightArrow, modifierFlags: [])
        expect(kept, "value == '0:08.0 of 0:08.0'")
        app.typeKey(.rightArrow, modifierFlags: [])
        expect(kept, "value == '0:03.0 of 0:03.0'")
        drag(end, by: -200)
        // The keyboard moves a handle by a second, and by a frame.
        app.typeKey(.tab, modifierFlags: [])
        let before = text(start)
        app.typeKey(.rightArrow, modifierFlags: .shift)
        XCTAssertNotEqual(text(start), before)
        app.buttons["Whole clip"].click()
        expect(kept, "value == '0:03.0 of 0:03.0'")
        app.typeKey(.escape, modifierFlags: [])
        expect(kept, "exists == false")
        expect(clip(3), "isHittable == true")
        // Put back as it was, it has no edits of its own.
        XCTAssertFalse(clip(1).label.hasSuffix("Edited"))
        XCTAssertFalse(clip(2).label.hasSuffix("Edited"))
        expect(clip(3), "label ENDSWITH 'Edited'")

        clip(3).doubleClick()
        expect(kept, "value == '\(first)'")
        app.typeKey(.escape, modifierFlags: [])
        expect(kept, "exists == false")
        expect(clip(3), "isHittable == true")
        clip(3).click()
        XCUIElement.perform(withKeyModifiers: .shift) { clip(2).click() }
        let stabilize = app.switches.matching(NSPredicate(format: "label BEGINSWITH 'Stabilize'")).firstMatch
        if stabilize.exists { stabilize.click() }
        export.click()
        let done = app.buttons.matching(NSPredicate(format: "label == 'Show in Finder'"))
        XCTAssert(done.element(boundBy: 1).waitForExistence(timeout: 120), "two clips done")
        // What the window said is what the file has.
        let work = ProcessInfo.processInfo.environment["STEADY_UI_WORK"] ?? ""
        try first.write(toFile: work + "/kept", atomically: true, encoding: .utf8)
    }

    private func drag(_ handle: XCUIElement, by distance: Double) {
        let middle = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        middle.press(forDuration: 0.1, thenDragTo: middle.withOffset(CGVector(dx: distance, dy: 0)), withVelocity: .slow, thenHoldForDuration: 0.2)
    }

    func test3QuittingHalfwayAsksFirst() throws {
        try launch(savingIn: "quit")
        XCTAssert(clip(4).waitForExistence(timeout: 30))
        app.typeKey("a", modifierFlags: .command)
        export.click()
        app.typeKey("q", modifierFlags: .command)
        let keep = app.dialogs.buttons["Keep exporting"]
        XCTAssert(keep.waitForExistence(timeout: 10))
        keep.click()
        XCTAssert(app.descendants(matching: .any)["row-C0004"].exists)
        app.typeKey("q", modifierFlags: .command)
        app.dialogs.buttons["Quit"].click()
        XCTAssert(app.wait(for: .notRunning, timeout: 15))
    }
}
