import XCTest
@MainActor final class Release:XCTestCase {
    let app=XCUIApplication()
    func snap(_ name:String) {
        let photo=XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        photo.name=name
        photo.lifetime = .keepAlways
        add(photo)
    }
    func testTour() {
        app.launchArguments=["-appearance","Light","-AppleLanguages","(en)"]
        app.launch()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout:6))
        sleep(5)
        snap("Tour")
        XCTAssertFalse(app.buttons["Demo unavailable. Try again."].exists)
        let done=app.buttons["FinishGuide"]
        if done.exists {done.tap()} else {app.buttons["Skip"].tap()}
        XCTAssertTrue(app.buttons["Select"].waitForExistence(timeout:4) || app.buttons["Browse"].exists)
        snap("Main")
    }
    func testStore(){
        app.launchArguments=["-welcomeComplete","YES","-appearance","Light","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["Select"].waitForExistence(timeout:7))
        sleep(1)
        snap("Wheel")
        XCUIDevice.shared.orientation = .landscapeLeft
        let song=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Golden Hour,'")).firstMatch
        guard song.waitForExistence(timeout:12) else {snap("Missing");XCTFail("no demo library");return}
        XCTAssertFalse(app.sliders["Open Pod volume"].exists)
        song.tap()
        sleep(3)
        XCTAssertTrue(app.sliders["Playback position"].isHittable)
        snap("Library")
        let scrubber = app.sliders["Playback position"]
        scrubber.adjust(toNormalizedSliderPosition: 0.5)
        snap("Seek")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.staticTexts["Now playing"].waitForExistence(timeout:6))
        sleep(1)
        snap("Song")
        XCUIDevice.shared.orientation = .landscapeLeft
        app.buttons["Radio"].tap()
        let station=app.buttons.matching(NSPredicate(format:"label CONTAINS 'Open Pod Radio' AND NOT label CONTAINS 'favorite'")).firstMatch
        guard station.waitForExistence(timeout:8) else {snap("NoRadio");XCTFail("no radio");return}
        station.tap()
        sleep(5)
        snap("Radio")
        app.buttons["Play or pause"].tap()
    }
}
