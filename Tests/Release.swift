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
        app.launchArguments=["-practiceWheel","-welcomeComplete","YES","-appearance","Light","-AppleLanguages","(en)"]
        app.launch()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout:6))
        sleep(5)
        snap("Tour")
        XCTAssertFalse(app.buttons["Demo unavailable. Try again."].exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        sleep(2)
        snap("TourLandscape")
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.staticTexts["Demo complete"].waitForExistence(timeout:45))
        snap("WheelEnd")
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
    func testVisualizerSettings(){
        app.launchArguments=["-welcomeComplete","YES","-appearance","Dark","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        guard app.buttons["Settings"].waitForExistence(timeout:12) else {snap("NoSettings"); XCTFail();return}
        app.buttons["Settings"].tap()
        let settings=app.staticTexts["Library & gestures"]
        guard settings.waitForExistence(timeout:5) else {snap("Settings"); XCTFail();return}
        settings.tap()
        let radio=app.switches["Radio visualizer"]
        let song=app.switches["Song visualizer instead of artwork"]
        guard radio.waitForExistence(timeout:5),song.exists else {snap("Options");XCTFail();return}
        let initial=radio.value as? String
        let track=song.value as? String
        radio.coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap()
        XCTAssertNotEqual(initial, radio.value as? String)
        XCTAssertEqual(track,song.value as? String)
        snap("Options")
        radio.coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap()
        song.coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap()
        XCTAssertNotEqual(track,song.value as? String)
        XCTAssertEqual(initial,radio.value as? String)
        song.coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap()
    }
    func testStore(){ playback(meter:true) }
    func testStaticRadio(){ playback(meter:false) }
    private func playback(meter:Bool){
        app.launchArguments=["-welcomeComplete","YES","-radioMeter",meter ? "YES":"NO","-songMeter",meter ? "YES":"NO","-appearance",meter ? "Dark":"Light","-AppleLanguages","(en)"]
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
        snap(meter ? "SongMeter":"SongArt")
        if !meter {
            app.buttons["Next"].tap()
            sleep(1)
            snap("NextArt")
            app.buttons["Next"].tap()
            sleep(1)
            snap("ThirdArt")
        }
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
        snap(meter ? "LiveMeter":"StaticRadio")
        app.buttons["Play or pause"].tap()
        sleep(1)
        snap("PausedMeter")
    }
}
