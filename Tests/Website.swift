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
        app.launchArguments=["-welcomeComplete","YES","-appearance",look,"-AppleLanguages","(en)","-playerFinish","0"]
        app.launch()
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
            let song=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Golden Hour,'")).firstMatch
            guard song.waitForExistence(timeout:10) else {snap("Missing");XCTFail("No song");return}
            song.tap()
            sleep(3)
            snap("Library"+look)
            app.buttons["Play or pause"].tap()
            app.terminate()
        }
    }
}
