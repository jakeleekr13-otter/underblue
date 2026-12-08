import XCTest

/// Rotate in the photo editor: hidden while the photo is analysed, then on the preview's top left.
/// Each press turns 90° clockwise, and a 90° turn makes a wide photo tall.
/// Needs a photo in the app's Documents, copied there before the run (`simctl get_app_container … data`).
/// The file name comes from `UI_TEST_PHOTO`; without it the test is skipped.
final class PhotoRotationUITests: XCTestCase {
    @MainActor
    func testRotateTurnsThePhotoPreview() throws {
        guard let file = ProcessInfo.processInfo.environment["UI_TEST_PHOTO"] ?? ProcessInfo.processInfo.environment["TEST_RUNNER_UI_TEST_PHOTO"]
        else { throw XCTSkip("set UI_TEST_PHOTO to a file in the app's Documents") }
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["--ui-test-keychain=\(UUID().uuidString)", "--ui-test-open=\(file)",
                               "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let rotate = app.buttons["Rotate"]
        XCTAssertTrue(rotate.waitForExistence(timeout: 120), "Rotate did not show: the analysis did not end in 120 s")
        let preview = app.otherElements["Photo preview"]
        XCTAssertTrue(preview.exists)
        XCTAssertLessThan(rotate.frame.midX, preview.frame.midX, "Rotate is not on the left")
        XCTAssertLessThan(rotate.frame.midY, preview.frame.midY, "Rotate is not at the top")
        XCTAssertEqual(rotate.value as? String, "0°")
        attach("before")
        rotate.tap()
        XCTAssertEqual(rotate.value as? String, "90°")
        sleep(3)
        attach("after 90")
        for expected in ["180°", "270°", "0°"] {
            rotate.tap()
            XCTAssertEqual(rotate.value as? String, expected)
        }
        sleep(3)
        attach("after 360")
        // Compare shows the original with the same turn.
        rotate.tap()
        app.buttons["Compare"].tap()
        sleep(3)
        attach("compare at 90")
    }

    @MainActor
    private func attach(_ name: String) {
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }
}
