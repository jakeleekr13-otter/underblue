import XCTest

/// The LUT pad in the photo editor. A drag on the pad does not scroll, so the area beside it must still scroll
/// back to the presets, and Auto must be reachable (iPhone 17, Jake 8 Dec 2026).
final class LookPadUITests: XCTestCase {
    @MainActor
    func testPadLeavesThePresetsAndAutoReachable() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-keychain=look-pad", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let opener = app.selectPhotoButton
        XCTAssertTrue(opener.waitForExistence(timeout: 10))
        opener.tap()
        let cell = app.images.matching(identifier: "PXGGridLayout-Info").firstMatch
        XCTAssertTrue(cell.waitForExistence(timeout: 30))
        cell.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
        app.confirmPhotoPicker()
        let export = app.buttons["Export"]
        XCTAssertTrue(export.waitForExistence(timeout: 30))
        expectation(for: NSPredicate(format: "enabled == true"), evaluatedWith: export)
        waitForExpectations(timeout: 60)

        let lut = app.buttons["LUT"]
        XCTAssertTrue(lut.waitForExistence(timeout: 5))
        for _ in 0..<3 where lut.frame.maxX > app.frame.maxX { app.buttons["Tropical"].swipeLeft() }
        lut.tap()
        let warmth = app.sliders["Cool – Warm"]
        XCTAssertTrue(warmth.waitForExistence(timeout: 5))
        save(app, "1-lut")

        // Drag the dot to the bottom right. The readout goes from "0" to "100"; the pad must not move with it.
        let padFrame = warmth.frame
        let pad = warmth.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        pad.press(forDuration: 0.05, thenDragTo: pad.withOffset(CGVector(dx: 150, dy: 150)))
        XCTAssertNotEqual(warmth.value as? String, "0")
        XCTAssertEqual(warmth.frame.minX, padFrame.minX, accuracy: 0.5, "the pad moved when the readout changed")
        let auto = app.buttons["Reset"]
        XCTAssertTrue(auto.isHittable, "Auto is not on screen")
        XCTAssertTrue(auto.isEnabled)
        save(app, "2-dragged")

        // Scroll down to Export from beside the pad, then back up to the presets the same way.
        func scroll(_ dy: CGFloat) {
            let beside = auto.coordinate(withNormalizedOffset: CGVector(dx: 2.5, dy: 0.5))
            beside.press(forDuration: 0.05, thenDragTo: beside.withOffset(CGVector(dx: 0, dy: dy)))
        }
        // isHittable is true for a button that is half on screen, so the frames are compared instead.
        let deep = app.buttons["Deep Dive"]
        let exportBefore = export.frame.minY, deepBefore = deep.frame.minY
        scroll(-250)
        XCTAssertLessThan(export.frame.minY, exportBefore - 10, "a drag beside the pad did not scroll down")
        save(app, "3-down")
        scroll(250)
        XCTAssertEqual(deep.frame.minY, deepBefore, accuracy: 2, "a drag beside the pad did not scroll back up")
        XCTAssertTrue(deep.isHittable, "the presets cannot be reached")
        save(app, "4-up")
        deep.tap()
        XCTAssertTrue(app.sliders["Filter intensity"].waitForExistence(timeout: 5))
        XCTAssertFalse(warmth.exists)
    }

    @MainActor private func save(_ app: XCUIApplication, _ name: String) {
        let a = XCTAttachment(screenshot: app.screenshot()); a.name = name; a.lifetime = .keepAlways; add(a)
        if let dir = ProcessInfo.processInfo.environment["LOOK_PAD_SHOTS"] {
            try? app.screenshot().pngRepresentation.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        }
    }
}
