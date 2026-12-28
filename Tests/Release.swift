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
        app.launchArguments=["-welcomeComplete","NO","-appearance","Light","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        let center = app.buttons["PracticeSelect"]
        guard center.waitForExistence(timeout:25) else { snap("NoPracticeWheel"); XCTFail("No wheel"); return }
        snap("Tour")
        center.tap()
        XCTAssertTrue(app.staticTexts["Volume"].waitForExistence(timeout:3))
        app.buttons["Next"].tap()
        XCTAssertTrue(app.staticTexts["City Lights"].exists)
        app.buttons["Previous"].tap()
        XCTAssertTrue(app.staticTexts["Golden Hour"].exists)
        app.buttons["Play or pause"].tap()
        app.buttons["Menu"].tap()
        XCTAssertTrue(app.staticTexts["Sea Glass"].exists)
        let done=app.buttons["FinishGuide"]
        if done.exists {done.tap()} else {app.buttons["Skip"].tap()}
        XCTAssertTrue(app.buttons["Select"].waitForExistence(timeout:4) || app.buttons["Browse"].exists)
        snap("Main")
    }
    func testEmptyDownloads() {
        app.launchArguments=["-welcomeComplete","YES","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        guard app.buttons["Browse"].waitForExistence(timeout:20) else { snap("NoBrowse"); XCTFail("No Browse"); return }
        app.buttons["Browse"].tap()
        app.buttons["Downloads"].tap()
        XCTAssertTrue(app.staticTexts["No downloads yet"].waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["Press and hold a song in the library, then choose Download locally."].exists)
        snap("EmptyDownloads")
        app.buttons["OK"].tap()
        XCUIDevice.shared.orientation = .landscapeLeft
        let artist = app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Artist'")).firstMatch
        if artist.waitForExistence(timeout:15) {
            XCTAssertEqual(artist.frame.height,44,accuracy:1)
            snap("Landscape")
            app.buttons["Downloads"].tap()
            XCTAssertTrue(app.staticTexts["No downloads yet"].waitForExistence(timeout:5))
            snap("LandscapeEmpty")
        } else { snap("NoFilters"); XCTFail("Missing Artist header") }
        XCUIDevice.shared.orientation = .portrait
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
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.staticTexts["Live radio"].waitForExistence(timeout:8))
        sleep(2)
        snap("LiveMeter")
        app.buttons["Play or pause"].tap()
        sleep(1)
        snap("PausedMeter")
    }
}
