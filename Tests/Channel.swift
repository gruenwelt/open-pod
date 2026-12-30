import XCTest
@MainActor final class Channel:XCTestCase {
    let app=XCUIApplication()
    func snap(_ name:String) {
        let photo=XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        photo.name=name
        photo.lifetime = .keepAlways
        add(photo)
    }
    func testChannel(){
        app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-appearance","Light","-AppleLanguages","(en)"]
        app.launch()
        XCTAssertTrue(app.buttons["Browse"].waitForExistence(timeout:8))
        for name in ["Previous","Next","Play or pause","AirPlay"]{
            let b=app.buttons[name]
            print("POSITION",name,b.frame)
            XCTAssertGreaterThanOrEqual(b.frame.minX,29.9)
            XCTAssertGreaterThanOrEqual(max(app.frame.width,app.frame.height)-b.frame.maxX,29.9)
            XCTAssertGreaterThanOrEqual(b.frame.width,43.9)
        }
        snap("Library")
        app.buttons["Radio"].tap()
        let station=app.buttons.matching(NSPredicate(format:"label CONTAINS 'Open Pod Radio' AND NOT label CONTAINS 'favorite'")).firstMatch
        guard station.waitForExistence(timeout:10) else {snap("Missing");XCTFail("Station missing");return}
        XCTAssertFalse(app.buttons["United Kingdom"].exists)
        snap("Station")
        station.tap()
        let metadata=app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS 'Open Pod Studio'")).firstMatch
        XCTAssertTrue(metadata.waitForExistence(timeout:14))
        sleep(3)
        snap("Live")
        XCTAssertTrue(app.staticTexts["Demo"].firstMatch.exists)
        app.buttons["Play or pause"].tap()
    }
}
