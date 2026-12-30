import XCTest
@MainActor final class Website:XCTestCase {
    let app=XCUIApplication()
    func snap(_ name:String) {
        let photo=XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        photo.name=name
        photo.lifetime = .keepAlways
        add(photo)
    }
    func start(_ look:String){
        app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-appearance",look,"-AppleLanguages","(en)","-playerFinish","0"]
        app.launch()
    }
    func testSiri(){
        start("Dark")
        XCUIDevice.shared.orientation = .portrait
        guard app.buttons["Settings"].waitForExistence(timeout:12) else {XCTFail();return}
        app.buttons["Settings"].tap()
        let siri=app.staticTexts["Siri & Shortcuts"]
        guard siri.waitForExistence(timeout:6) else {snap("Settings");XCTFail();return}
        if !siri.isHittable { app.swipeUp() }
        siri.tap()
        let examples = app.buttons["Music"].firstMatch
        for _ in 0..<3 where !examples.isHittable { app.swipeUp() }
        examples.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS 'Shuffle music in'")).firstMatch.waitForExistence(timeout:5))
        snap("Siri")
    }
    func testCover(){
        for look in ["Light","Dark"] {
            start(look)
            guard app.buttons["Radio"].waitForExistence(timeout:6) && app.buttons["Select"].exists else {snap("Missing");XCTFail("Not on cover");return}
            app.buttons["Radio"].tap()
            let channel=app.buttons.matching(NSPredicate(format:"label CONTAINS 'Open Pod Radio'")).firstMatch
            guard channel.waitForExistence(timeout:10) else {snap("Empty");XCTFail("Missing station");return}
            sleep(1)
            snap("Radio"+look)
            app.terminate()
        }
    }
    func testInside(){
        for look in ["Light","Dark"] {
            start(look)
            if app.buttons["Navidrome"].firstMatch.waitForExistence(timeout:5) { app.buttons["Navidrome"].firstMatch.tap() }
            let song=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Golden Hour'")).firstMatch
            guard song.waitForExistence(timeout:10) else {snap("Missing");XCTFail("No song");return}
            song.tap()
            sleep(3)
            snap("Library"+look)
            app.buttons["Play or pause"].tap()
            app.terminate()
        }
    }
}
