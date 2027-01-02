import XCTest
@MainActor final class FirstLaunchUI:XCTestCase {
    func testDeclineThenOptIn() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        let finish = app.buttons["FinishGuide"]
        XCTAssertTrue(finish.waitForExistence(timeout:12))
        finish.tap()
        XCTAssertTrue(app.buttons["No thanks"].waitForExistence(timeout:6))
        let image=XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        image.name="ChooseLibrary"; image.lifetime = .keepAlways; add(image)
        app.buttons["No thanks"].tap()
        app.buttons["Settings"].firstMatch.tap()
        let connect = app.buttons["Virtual demo server"].firstMatch
        XCTAssertTrue(connect.waitForExistence(timeout:6))
        connect.tap()
        XCTAssertTrue(app.buttons["Browse"].firstMatch.waitForExistence(timeout:6))
        app.buttons["Settings"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Library & gestures"].firstMatch.waitForExistence(timeout:6))
    }
}
@MainActor final class Release:XCTestCase {
    let app=XCUIApplication()
    func snap(_ name:String) {
        let photo=XCTAttachment(screenshot:XCUIScreen.main.screenshot())
        photo.name=name
        photo.lifetime = .keepAlways
        add(photo)
    }
    func testKaraoke() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)","-localPlayback","NO"]
        app.launch()
        func tap(_ name:String) {
            let item = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@",name)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:8),name)
            item.tap()
        }
        tap("Karaoke")
        tap("Duet")
        let first = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@", "Golden Hour")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout:8))
        XCTAssertTrue((first.value as? String)?.contains("Timed lyrics") == true)
        for id in ["SongTiming","SongBacking"] {
            let item=app.buttons[id].firstMatch
            XCTAssertTrue(item.isHittable)
            item.tap()
            let close=app.buttons["CloseKaraokeAction"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout:6))
            close.tap()
            XCTAssertTrue(first.waitForExistence(timeout:6))
            XCTAssertFalse(app.buttons["KaraokeBackToSongs"].exists)
        }
        tap("Timed lyrics")
        XCTAssertTrue(first.exists)
        tap("Backing track")
        XCTAssertTrue(app.staticTexts["No songs found."].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(first.exists)
        tap("Backing track")
        tap("Timed lyrics")
        tap("Add to queue")
        snap("KaraokeLibrary")
        tap("Golden Hour")
        XCTAssertTrue(app.buttons["KaraokeBackToSongs"].waitForExistence(timeout:6))
        sleep(5)
        snap("KaraokeStage")
        tap("Play or pause")
        app.sliders["Playback position"].adjust(toNormalizedSliderPosition:0.5)
        tap("Karaoke settings")
        let monitor = app.switches["Hear my voice"].firstMatch
        XCTAssertTrue(monitor.waitForExistence(timeout:6))
        XCTAssertEqual(monitor.value as? String,"0")
        sleep(1)
        snap("KaraokeControls")
        let music = app.sliders["Music volume"].firstMatch
        let voice = app.sliders["Voice volume"].firstMatch
        let reverb = app.sliders["Reverb"].firstMatch
        XCTAssertTrue(music.isHittable && voice.isHittable)
        let defaultMusic = music.value as? String
        voice.adjust(toNormalizedSliderPosition:0.65)
        XCTAssertEqual(music.value as? String,defaultMusic)
        music.adjust(toNormalizedSliderPosition:0.35)
        XCTAssertNotEqual(music.value as? String,defaultMusic)
        if !reverb.isHittable { app.collectionViews.firstMatch.swipeUp() }
        reverb.adjust(toNormalizedSliderPosition:0.3)
        let loop = app.buttons["Set loop start"].firstMatch
        for _ in 0..<3 where !loop.isHittable { app.collectionViews.firstMatch.swipeUp() }
        XCTAssertTrue(loop.isHittable)
        app.collectionViews.firstMatch.swipeUp()
        for id in ["KaraokeLyricsPlugin","KaraokeSaveFolder","KaraokeTextSize"] {
            XCTAssertFalse(app.descendants(matching:.any)[id].firstMatch.exists)
        }
        XCTAssertFalse(app.switches["Ask to remove vocals"].firstMatch.exists)
        tap("Set loop start")
        tap("Clear loop")
        tap("Done")
        sleep(1)
        tap("Party queue")
        XCTAssertTrue(app.staticTexts["Party queue"].firstMatch.waitForExistence(timeout:5))
        tap("Done")
        sleep(1)
        tap("Next")
        XCTAssertTrue(app.staticTexts["City Lights"].firstMatch.waitForExistence(timeout:5))
        tap("KaraokeBackToSongs")
        XCTAssertTrue(app.buttons["Duet"].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["KaraokePlayback"].exists)
        tap("Done")
        XCTAssertTrue(app.buttons["Browse"].firstMatch.waitForExistence(timeout:5))
    }
    func testKaraokePluginSettings() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)","-localPlayback","NO"]
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:8))
        settings.tap()
        let entry = app.descendants(matching:.any)["KaraokePreferences"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout:8))
        if !entry.isHittable { app.collectionViews.firstMatch.swipeUp() }
        entry.tap()
        let plugin = app.descendants(matching:.any)["KaraokeLyricsPlugin"].firstMatch
        XCTAssertTrue(plugin.waitForExistence(timeout:6))
        XCTAssertTrue(app.switches["Ask to remove vocals"].firstMatch.exists)
        let warning = app.staticTexts.matching(NSPredicate(format:"label CONTAINS 'UVR-MDX-Net Inst HQ 3' AND label CONTAINS 'Older iPhones'")).firstMatch
        XCTAssertTrue(warning.exists)
        let size = app.descendants(matching:.any)["KaraokeTextSize"].firstMatch
        XCTAssertTrue(size.isHittable)
        XCTAssertTrue(plugin.isHittable)
        snap("KaraokePlugin")
        let folder = app.descendants(matching:.any)["KaraokeSaveFolder"].firstMatch
        XCTAssertTrue(folder.waitForExistence(timeout:5))
        folder.tap()
        let pick = app.descendants(matching:.any)["PickKaraokeFolder"].firstMatch
        XCTAssertTrue(pick.waitForExistence(timeout:5))
        XCTAssertTrue(pick.isHittable)
        let audio=app.switches["Backing tracks & vocals"].firstMatch
        let lyrics=app.switches["Lyrics & timestamps"].firstMatch
        XCTAssertEqual(audio.value as? String,"1")
        XCTAssertEqual(lyrics.value as? String,"0")
        XCTAssertEqual(app.switches["Timing adjustments"].firstMatch.value as? String,"0")
        XCTAssertTrue(app.staticTexts["Album and song folders are created automatically."].firstMatch.exists)
        snap("SaveFolder")
        pick.tap()
        let cancel = app.buttons["Cancel"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout:25))
        snap("FolderPicker")
        cancel.tap()
        XCTAssertTrue(pick.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["Disconnect folder"].firstMatch.exists)
        lyrics.coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap()
        XCTAssertEqual(lyrics.value as? String,"1")
        XCTAssertEqual(audio.value as? String,"1")
        lyrics.coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap()
        // The narrow cover screen puts Back in a side rail outside the navigation bar.
        func goBack() {
            let arrow = app.buttons.matching(NSPredicate(format:"identifier == 'BackButton' OR label == 'Back'")).firstMatch
            XCTAssertTrue(arrow.waitForExistence(timeout:5))
            arrow.tap()
        }
        goBack()
        XCTAssertTrue(folder.waitForExistence(timeout:5))
        goBack()
        let done = app.buttons["Done"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout:5))
        done.tap()
        let karaoke = app.buttons["Karaoke"].firstMatch
        XCTAssertTrue(karaoke.waitForExistence(timeout:6))
        karaoke.tap()
        XCTAssertTrue(app.buttons["Duet"].firstMatch.waitForExistence(timeout:6))
        XCTAssertFalse(app.buttons["Karaoke settings"].firstMatch.exists)
    }

    func testSettingsDoneAndKaraokeSource() {
        continueAfterFailure = false
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)",
                               "-libraryLayout","contemporary","-appearance","Dark","-localPlayback","NO"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let settings = app.buttons["Settings"].firstMatch
        for (dx,dy) in [(0.0,0.0),(-19.0,0.0),(19.0,0.0),(0.0,-20.0),(0.0,20.0)] {
            XCTAssertTrue(settings.waitForExistence(timeout:8))
            settings.tap()
            let done = app.navigationBars.buttons["Done"].firstMatch
            XCTAssertTrue(done.waitForExistence(timeout:6))
            sleep(1)
            if dx == 0 && dy == 0 { snap("SettingsDone") }
            XCTAssertTrue(done.isHittable)
            done.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
                .withOffset(CGVector(dx:dx,dy:dy)).tap()
            XCTAssertTrue(done.waitForNonExistence(timeout:4))
        }
        let source = app.buttons["Source"].firstMatch
        XCTAssertTrue(source.waitForExistence(timeout:6))
        source.tap()
        let entry = app.buttons["Karaoke"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout:6))
        sleep(1)
        snap("KaraokeSource")
        entry.tap()
        XCTAssertTrue(app.buttons["Duet"].firstMatch.waitForExistence(timeout:6))
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Duet"].firstMatch.waitForNonExistence(timeout:4))
    }
    func testKaraokeLandscape() {
        continueAfterFailure = false
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)","-localPlayback","NO","-libraryLayout","classic"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let entry = app.buttons["Karaoke"].firstMatch
        XCTAssertTrue(entry.waitForExistence(timeout:8))
        entry.tap()
        let song = app.buttons["Sea Glass"].firstMatch
        XCTAssertTrue(song.waitForExistence(timeout:6))
        song.tap()
        sleep(5)
        snap("KaraokeLandscape")
        let play = app.buttons["KaraokePlayback"]
        XCTAssertTrue(play.isHittable)
        play.tap()
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["KaraokeBackToSongs"].waitForExistence(timeout:5))
        app.buttons["KaraokeBackToSongs"].tap()
        XCTAssertTrue(app.buttons["Duet"].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["KaraokePlayback"].exists)
    }
    func testKaraokeMicDenied() {
        continueAfterFailure = false
        app.resetAuthorizationStatus(for:.microphone)
        defer { app.resetAuthorizationStatus(for:.microphone) }
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)","-localPlayback","NO"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        for label in ["Karaoke","Golden Hour","Microphone"] {
            let item = app.buttons[label].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:8))
            item.tap()
        }
        let springboard = XCUIApplication(bundleIdentifier:"com.apple.springboard")
        let reject = springboard.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Don'")).firstMatch
        XCTAssertTrue(reject.waitForExistence(timeout:6))
        reject.tap()
        let explanation = app.alerts.firstMatch
        XCTAssertTrue(explanation.waitForExistence(timeout:6))
        explanation.buttons["OK"].tap()
        XCTAssertTrue(app.buttons["KaraokePlayback"].isEnabled)
        app.buttons["KaraokeBackToSongs"].tap()
        XCTAssertTrue(app.buttons["Duet"].firstMatch.waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["KaraokePlayback"].exists)
    }
    func testTourHolds() {
        app.launchArguments=["-practiceWheel","-welcomeComplete","YES","-demoChoice","allow","-appearance","Light","-AppleLanguages","(en)"]
        app.launch()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout:8))
        let start=Date()
        for second in [8,9,10,11,12,13,14] {
            Thread.sleep(until:start.addingTimeInterval(Double(second)))
            snap("Hold-\(second)")
        }
        XCTAssertFalse(app.buttons["Demo unavailable. Try again."].exists)
    }
    func testTour() {
        app.launchArguments=["-practiceWheel","-welcomeComplete","YES","-demoChoice","allow","-appearance","Light","-AppleLanguages","(en)"]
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
        app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        guard app.buttons["Browse"].waitForExistence(timeout:20) else { snap("NoBrowse"); XCTFail("No Browse"); return }
        app.buttons["Browse"].tap()
        XCTAssertFalse(app.buttons["Downloads"].exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["Radio"].waitForExistence(timeout:8))
        XCTAssertFalse(app.buttons["Downloads"].exists)
        XCUIDevice.shared.orientation = .portrait
    }
    func testSettingsScrolling() {
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        let settings = app.buttons["Settings"]
        for _ in 0..<2 {
            XCTAssertTrue(settings.waitForExistence(timeout:8))
            settings.tap()
            let done = app.buttons["Done"].firstMatch
            XCTAssertTrue(done.waitForExistence(timeout:5))
            app.swipeUp()
            let support = app.staticTexts["Show demo"].firstMatch
            for _ in 0..<5 where !support.isHittable { app.swipeUp() }
            XCTAssertTrue(support.isHittable)
            app.swipeDown()
            done.tap()
            XCTAssertTrue(done.waitForNonExistence(timeout:4))
        }
    }

    func testVisualizerSettings(){
        app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-appearance","Dark","-AppleLanguages","(en)"]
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
    func testLandscapeLibraryReturn() {
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)","-interval","0"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = .portrait }
        let radio = app.buttons["Radio"].firstMatch
        XCTAssertTrue(radio.waitForExistence(timeout:10))
        radio.tap()
        let station = app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Open Pod Radio'")).firstMatch
        XCTAssertTrue(station.waitForExistence(timeout:5))
        app.buttons["Settings"].tap()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(station.waitForExistence(timeout:5))
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.buttons["Select"].waitForExistence(timeout:6))
        XCUIDevice.shared.orientation = .landscapeRight
        XCTAssertTrue(station.waitForExistence(timeout:5))
        app.buttons["Demo"].firstMatch.tap()
        let row = app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Golden Hour,'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout:15))
        app.buttons["Demo"].firstMatch.tap()
        XCTAssertTrue(row.exists)
    }

    func testLayoutPreview() {
        for mode in ["contemporary","reimagined","classic"] {
            app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-libraryLayout",mode,"-AppleLanguages","(en)","-appearance","Light"]
            // Launch arguments take precedence over Settings. Exercise the picker without an override.
            if mode == "reimagined" {
                app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)","-appearance","Light"]
            }
            app.launch()
            XCUIDevice.shared.orientation = .landscapeLeft
            let song=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Golden Hour'")).firstMatch
            XCTAssertTrue(song.waitForExistence(timeout:10))
            sleep(1)
            snap(mode.capitalized)
            if mode == "contemporary" {
                XCTAssertFalse(app.buttons["Play or pause"].exists)
                XCTAssertTrue(app.buttons["Random Albums"].waitForExistence(timeout:4))
                XCTAssertTrue(app.buttons["ShelfArtist"].firstMatch.exists)
                song.tap()
                XCTAssertTrue(app.sliders["Playback position"].waitForExistence(timeout:5))
                XCTAssertFalse(app.buttons["Random Albums"].exists)
                XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Open Pod Sessions")).firstMatch.waitForExistence(timeout:5))
                XCTAssertTrue(app.buttons["Sort.Song"].exists)
                sleep(1)
                snap("HomeAlbum")
                app.buttons["ExpandPlayback"].firstMatch.tap()
                let collapse=app.buttons["CollapsePlayback"].firstMatch
                XCTAssertTrue(collapse.waitForExistence(timeout:6))
                XCTAssertTrue(collapse.isHittable)
                sleep(1)
                snap("ExpandedSong")
                app.buttons["Play or pause"].firstMatch.tap()
                app.buttons["Play or pause"].firstMatch.tap()
                collapse.tap()
                XCTAssertTrue(app.buttons["Sort.Song"].waitForExistence(timeout:5))
                app.buttons["Radio"].firstMatch.tap()
                sleep(1)
                snap("ModernRadio")
                app.buttons["Home"].firstMatch.tap()
                XCTAssertTrue(song.waitForExistence(timeout:5))
                app.buttons["Library"].firstMatch.tap()
                sleep(1)
                snap("ModernSongs")
            }
            if mode == "reimagined" {
                XCUIDevice.shared.orientation = .portrait
                app.buttons["Settings"].firstMatch.tap()
                sleep(1)
                snap("Settings")
                let picker = app.descendants(matching:.any).matching(identifier:"LibraryLayout").firstMatch
                for _ in 0..<5 where !picker.exists || !picker.isHittable { app.collectionViews.firstMatch.swipeUp(velocity:.slow) }
                snap("PickerArea")
                XCTAssertTrue(picker.isHittable)
                picker.tap()
                app.buttons["Classic Reimagined"].firstMatch.tap()
                XCTAssertTrue(picker.label.contains("Classic Reimagined") || picker.value as? String == "Classic Reimagined")
                picker.tap()
                snap("LayoutPicker")
                app.buttons["Contemporary"].firstMatch.tap()
                app.buttons["Done"].firstMatch.tap()
                XCUIDevice.shared.orientation = .landscapeLeft
                XCTAssertTrue(app.buttons["Home"].firstMatch.waitForExistence(timeout:6))
            }
            app.terminate()
        }
        XCUIDevice.shared.orientation = .portrait
    }
    func testFrontLyrics() {
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-showInfo","YES","-showStars","YES","-AppleLanguages","(en)"]
        app.launchEnvironment["POD_TEST_LYRICS"] = """
        {"structuredLyrics":[{"line":[{"value":"Plain version"}]},{"line":[
          {"start":0,"value":"First light on the water"},
          {"start":3000,"value":"A path through the trees"},
          {"start":6000,"value":"Footsteps in the sand"},
          {"start":9000,"value":"The last ferry home"},
          {"start":12000,"value":"The distant shoreline"}
        ]}]}
        """
        app.launch()
        for name in ["Browse","Songs","Golden Hour"] {
            let item = app.buttons.matching(NSPredicate(format:"label BEGINSWITH %@",name)).firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:8))
            item.tap()
        }
        let close = app.buttons["Hide lyrics"]
        let header = app.staticTexts["Now playing"]
        let title = app.buttons.matching(NSPredicate(format:"label CONTAINS 'Golden Hour'")).firstMatch
        let stars = app.staticTexts["☆☆☆☆☆"]
        XCTAssertTrue(app.buttons["Play or pause"].waitForExistence(timeout:5))
        app.buttons["Play or pause"].tap()
        if close.exists { close.tap() }
        XCTAssertTrue(header.waitForExistence(timeout:5))
        XCTAssertTrue(stars.exists)
        title.tap()
        let toggle = app.switches["Lyrics on front screen"].firstMatch
        for _ in 0..<6 where !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.isHittable)
        toggle.coordinate(withNormalizedOffset:CGVector(dx:0.92,dy:0.5)).tap()
        XCTAssertEqual(toggle.value as? String,"1")
        snap("FrontSwitch")
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(close.waitForExistence(timeout:5))
        XCTAssertTrue(app.staticTexts["First light on the water"].exists)
        XCTAssertFalse(header.exists)
        XCTAssertFalse(stars.exists)
        XCTAssertFalse(title.label.contains("Open Pod Studio"))
        XCTAssertTrue(app.sliders["Playback position"].isHittable)
        snap("FrontLyrics")
        app.sliders["Playback position"].adjust(toNormalizedSliderPosition:0.55)
        XCTAssertTrue(app.staticTexts["The distant shoreline"].waitForExistence(timeout:4))
        app.buttons["Next"].tap()
        XCTAssertTrue(header.waitForExistence(timeout:5))
        XCTAssertFalse(close.exists)
        app.buttons["Previous"].tap()
        XCTAssertTrue(close.waitForExistence(timeout:5))
        close.tap()
        XCTAssertTrue(header.waitForExistence(timeout:5))
        XCTAssertTrue(stars.exists)
        XCTAssertFalse(close.exists)
        XCTAssertTrue(title.label.contains("Open Pod Studio"))
        snap("FrontRestored")
        app.buttons["Menu"].tap()
        app.buttons["Now playing"].firstMatch.tap()
        XCTAssertTrue(header.waitForExistence(timeout:5))
        XCTAssertFalse(close.exists)
    }

    func testStore(){ playback(meter:true) }
    func testStaticRadio(){ playback(meter:false) }
    private func playback(meter:Bool){
        app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-radioMeter",meter ? "YES":"NO","-songMeter",meter ? "YES":"NO","-appearance",meter ? "Dark":"Light","-AppleLanguages","(en)"]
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
        XCTAssertTrue(app.staticTexts["Demo"].firstMatch.waitForExistence(timeout:8))
        sleep(2)
        snap(meter ? "LiveMeter":"StaticRadio")
        app.buttons["Play or pause"].tap()
        sleep(1)
        snap("PausedMeter")
    }
}

@MainActor final class DeliveryUI:XCTestCase {
    let app=XCUIApplication()
    func testPlaybackAndExport() {
        continueAfterFailure = false
        app.launchArguments=["-localPlayback","NO","-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)"]
        app.launch()
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:12))
        settings.tap()
        let picker=app.buttons.matching(NSPredicate(format:"label CONTAINS 'Song playback'")).firstMatch
        XCTAssertFalse(picker.exists)
        XCTAssertFalse(app.staticTexts["Server & library"].exists)
        let export=app.staticTexts["Export my data"].firstMatch
        for _ in 0..<6 where !export.isHittable { app.swipeUp() }
        XCTAssertTrue(export.isHittable)
        export.tap()
        let originals=app.buttons["Export offline audio"]
        XCTAssertTrue(originals.waitForExistence(timeout:6))
        originals.tap()
        XCTAssertTrue(app.staticTexts["No saved audio."].waitForExistence(timeout:4))
        app.buttons["Export data to Files"].tap()
        if !app.buttons["Cancel"].firstMatch.waitForExistence(timeout:8) { XCTFail("No Cancel button");return }
        app.buttons["Cancel"].firstMatch.tap()
    }
}

@MainActor final class SettingsUI:XCTestCase {
    let app=XCUIApplication()
    func testSettingsPages() {
        continueAfterFailure=false
        app.launchArguments=["-localPlayback","NO","-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)"]
        app.launch()
        let settings=app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:10))
        settings.tap()
        let pages=["Library & gestures","Siri & Shortcuts","Widgets","Sound & transitions","Listening profiles","Audio & playback","Skins","Diagnostics","Export my data"]
        for title in pages {
            let item=app.staticTexts.matching(identifier:title).allElementsBoundByIndex.last ?? app.staticTexts[title].firstMatch
            for _ in 0..<4 where !item.isHittable { app.swipeUp() }
            XCTAssertTrue(item.isHittable,title)
            item.tap()
            let back=app.navigationBars.buttons.firstMatch
            XCTAssertTrue(back.waitForExistence(timeout:6),title)
            XCTAssertFalse(app.buttons["Done"].firstMatch.isHittable,title)
            back.tap()
            XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout:6),title)
            print("PAGE",title)
        }
    }
}

@MainActor final class RecognitionUI:XCTestCase {
    func testDemoRadio() {
        continueAfterFailure=false
        let app=XCUIApplication()
        app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.buttons["Radio"].waitForExistence(timeout:8))
        app.buttons["Radio"].tap()
        let station=app.buttons.matching(NSPredicate(format:"label CONTAINS 'Open Pod Radio' AND NOT label CONTAINS 'favorite'")).firstMatch
        guard station.waitForExistence(timeout:10) else { XCTFail("Missing station");return }
        station.tap()
        sleep(3)
        XCUIDevice.shared.orientation = .portrait
        XCTAssertTrue(app.staticTexts["Demo"].firstMatch.waitForExistence(timeout:10))
        sleep(3)
        app.buttons["Select"].press(forDuration:1.2)
        XCTAssertTrue(app.navigationBars["Radio Song"].waitForExistence(timeout:5))
        XCTAssertFalse(app.buttons["RadioIdentify"].exists)
        app.buttons["Done"].firstMatch.tap()
        app.buttons["Play or pause"].tap()
    }
}

@MainActor final class PreviewUI:XCTestCase {
    #if targetEnvironment(simulator)
    let app = XCUIApplication()
    #else
    let app = XCUIApplication(bundleIdentifier:"de.open-pod.player.preview11")
    #endif
    override func setUp() {
        super.setUp()
        continueAfterFailure = false
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-localPlayback","NO","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
    }
    func testFastWheel() {
        XCTAssertTrue(app.buttons["Browse"].firstMatch.waitForExistence(timeout:10))
        app.buttons["Browse"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Songs"].firstMatch.waitForExistence(timeout:8))
        app.buttons["Songs"].firstMatch.tap()
        let select = app.buttons["Select"].firstMatch
        XCTAssertTrue(select.waitForExistence(timeout:10))
        let ready = NSPredicate(format:"value != 'Artists' AND value != 'Songs' AND value != 'Browse' AND value != ''")
        XCTAssertTrue(XCTWaiter.wait(for:[XCTNSPredicateExpectation(predicate:ready,object:select)],timeout:25) == .completed)
        let before = String(describing: select.value)
        let center = select.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5))
        let r = select.frame.width
        let a = center.withOffset(CGVector(dx:-r*0.94,dy:-r*0.91))
        let b = center.withOffset(CGVector(dx:r*0.94,dy:-r*0.91))
        a.press(forDuration:0.06,thenDragTo:b,withVelocity:.fast,thenHoldForDuration:0)
        let after = String(describing:select.value)
        XCTAssertNotEqual(before,after)
        let snap = XCTAttachment(screenshot:app.screenshot()); snap.name="Wheel"; snap.lifetime = .keepAlways; add(snap)
    }
    func testLastPlayed() {
        XCTAssertTrue(app.buttons["Radio"].firstMatch.waitForExistence(timeout:10))
        app.buttons["Radio"].firstMatch.tap()
        let recent = app.buttons["Last played"].firstMatch
        XCTAssertTrue(recent.waitForExistence(timeout:15))
        recent.tap()
        XCTAssertTrue(app.staticTexts["Last played"].firstMatch.waitForExistence(timeout:6))
    }
    func testDownloads() {
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:10))
        settings.tap()
        let downloads = app.staticTexts.matching(identifier:"Downloads").allElementsBoundByIndex.last ?? app.staticTexts["Downloads"].firstMatch
        for _ in 0..<4 where !downloads.isHittable { app.swipeUp() }
        downloads.tap()
        XCTAssertTrue(app.switches["Offline mode"].firstMatch.waitForExistence(timeout:6))
        for title in ["Downloaded","Cached"] {
            let section = app.staticTexts.matching(NSPredicate(format:"label BEGINSWITH[c] %@",title)).firstMatch
            for _ in 0..<6 where !section.exists { app.swipeUp() }
            XCTAssertTrue(section.exists,title)
        }
    }
    func testSongSiri() {
        XCUIDevice.shared.siriService.activate(voiceRecognitionText:"Play Skyfall in Open Pod")
        sleep(7)
        let snap = XCTAttachment(screenshot:XCUIScreen.main.screenshot()); snap.name="Siri"; snap.lifetime = .keepAlways; add(snap)
        app.activate()
        if app.buttons["Now playing"].firstMatch.isHittable { app.buttons["Now playing"].firstMatch.tap() }
        if app.buttons["Player"].firstMatch.waitForExistence(timeout:2) { app.buttons["Player"].firstMatch.tap() }
        let title = app.descendants(matching:.any).matching(NSPredicate(format:"label CONTAINS[c] 'Skyfall'")).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout:8))
        app.buttons["Play or pause"].firstMatch.tap()
    }
}

extension PreviewUI {
    func testLibrarySkyfall() {
        let search = app.buttons["Search"].firstMatch
        XCTAssertTrue(search.waitForExistence(timeout:10))
        search.tap()
        let field = app.textFields["Song, artist or album"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout:6))
        field.tap()
        field.typeText("Skyfall\n")
        let result = app.buttons.matching(NSPredicate(format:"label CONTAINS[c] 'Skyfall'")).firstMatch
        XCTAssertTrue(result.waitForExistence(timeout:16))
        let snap = XCTAttachment(screenshot:app.screenshot()); snap.name="Skyfall search"; snap.lifetime = .keepAlways; add(snap)
    }
}

extension PreviewUI {
    func testSiriPreferences() {
        let settings = app.buttons["Settings"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout:10))
        settings.tap()
        let siri = app.staticTexts["Siri & Shortcuts"].firstMatch
        for _ in 0..<4 where !siri.isHittable { app.swipeUp() }
        siri.tap()
        let toggle = app.switches["Start music automatically"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout:8))
        let music = app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Play music'")).firstMatch
        XCTAssertTrue(music.exists)
        let example = app.buttons["Music"].firstMatch
        for _ in 0..<3 where !example.isHittable { app.swipeUp() }
        example.tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format:"label CONTAINS 'Skyfall in Open Pod'")).firstMatch.waitForExistence(timeout:5))
    }
}

extension Release {
    func testIconViews() {
        app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-libraryLayout","contemporary","-AppleLanguages","(en)","-songIcons","YES","-radioIcons","YES","-showAllRadio","YES"]
        app.launch()
        XCUIDevice.shared.orientation = .landscapeLeft
        let library=app.buttons["Library"].firstMatch
        XCTAssertTrue(library.waitForExistence(timeout:10))
        let homeSong=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Golden Hour'")).firstMatch
        XCTAssertTrue(homeSong.waitForExistence(timeout:8))
        homeSong.tap()
        XCTAssertTrue(app.sliders["Playback position"].waitForExistence(timeout:5))
        XCTAssertTrue(app.buttons.matching(NSPredicate(format:"label CONTAINS %@", "Open Pod Sessions")).firstMatch.waitForExistence(timeout:5))
        let song=app.buttons["SongIcon"].firstMatch
        XCTAssertTrue(song.waitForExistence(timeout:8))
        sleep(1)
        snap("SongIcons")
        song.tap()
        XCTAssertTrue(app.sliders["Playback position"].waitForExistence(timeout:5))
        app.buttons["Radio"].firstMatch.tap()
        let radio=app.buttons["StationIcon"].firstMatch
        XCTAssertTrue(radio.waitForExistence(timeout:8))
        sleep(1)
        snap("RadioIcons")
        radio.tap()
        XCTAssertTrue(app.buttons["Identify or save song"].firstMatch.waitForExistence(timeout:5))
        app.buttons["ExpandPlayback"].firstMatch.tap()
        let collapse=app.buttons["CollapsePlayback"].firstMatch
        XCTAssertTrue(collapse.waitForExistence(timeout:6))
        sleep(1)
        snap("ExpandedRadio")
        collapse.tap()
    }
}

extension Release {
    func testPortraitPlayback() throws {
        app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-libraryLayout","contemporary","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        try XCTSkipIf(min(app.frame.width,app.frame.height)<490,"Requires unfolded display")
        let song=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Golden Hour'")).firstMatch
        XCTAssertTrue(song.waitForExistence(timeout:10))
        song.tap()
        let expand=app.buttons["ExpandPlayback"].firstMatch
        XCTAssertTrue(expand.waitForExistence(timeout:6))
        expand.tap()
        let close=app.buttons["CollapsePlayback"].firstMatch
        XCTAssertTrue(close.waitForExistence(timeout:6))
        sleep(1)
        snap("PortraitPlayer")
        XCTAssertTrue(close.isHittable)
        close.tap()
    }
}

extension Release {
    private func auditButtonFrames(_ screen:String) {
        Thread.sleep(forTimeInterval:0.6)
        let bounds=app.frame
        for button in app.buttons.allElementsBoundByIndex {
            let frame=button.frame
            guard bounds.contains(CGPoint(x:frame.midX,y:frame.midY)), !frame.isEmpty else { continue }
            print("TARGET|\(screen)|\(Int(frame.width.rounded()))|\(Int(frame.height.rounded()))|\(button.label.prefix(45))")
        }
    }
    func testButtonFrames() {
        for style in ["classic","reimagined","contemporary"] {
            app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)","-libraryLayout",style]
            app.launch()
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(2)
            auditButtonFrames(style)
            if style=="contemporary" {
                let song=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Golden Hour'")).firstMatch
                if song.exists { song.tap() }
                auditButtonFrames("library")
                let expand=app.buttons["ExpandPlayback"].firstMatch
                if expand.exists {
                    expand.tap()
                    auditButtonFrames("expanded")
                    let timer = app.buttons["Sleep timer"].firstMatch
                    XCTAssertGreaterThanOrEqual(timer.frame.width,43.9)
                    XCTAssertGreaterThanOrEqual(timer.frame.height,43.9)
                    timer.coordinate(withNormalizedOffset:CGVector(dx:0.1,dy:0.5)).tap()
                    XCTAssertTrue(app.buttons["SleepMinutes.15"].waitForExistence(timeout:5))
                    app.buttons["Cancel"].firstMatch.tap()
                    app.buttons["CollapsePlayback"].firstMatch.tap()
                }
                app.buttons["Radio"].firstMatch.tap()
                auditButtonFrames("radio")
                XCUIDevice.shared.orientation = .portrait
                sleep(1)
                auditButtonFrames("wheel")
                let settings=app.buttons["Settings"].firstMatch
                if settings.exists {
                    settings.tap()
                    auditButtonFrames("settings")
                    app.swipeUp()
                    auditButtonFrames("settings2")
                }
            }
            app.terminate()
        }
    }
}

extension Release {
    func testButtonEdges() {
        app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)","-libraryLayout","contemporary"]
        func tapNearEdge(_ label:String) {
            let item=app.buttons[label].firstMatch
            XCTAssertTrue(item.waitForExistence(timeout:6))
            item.coordinate(withNormalizedOffset:CGVector(dx:0.5,dy:0.5)).withOffset(CGVector(dx:19,dy:0)).tap()
            sleep(1)
        }
        for label in ["Source","Search library","Settings","Saved Songs"] {
            app.launch()
            XCUIDevice.shared.orientation = .landscapeLeft
            sleep(1)
            if label=="Saved Songs" { app.buttons["Radio"].firstMatch.tap() }
            tapNearEdge(label)
            let opened = label=="Source" ? app.buttons["Demo"].firstMatch.exists :
                label=="Search library" ? app.textFields.firstMatch.exists :
                label=="Settings" ? app.buttons["Done"].firstMatch.exists :
                app.navigationBars.firstMatch.exists
            print("EDGETEST|\(label)|\(opened)")
            if label=="Settings" {
                if !opened { app.buttons[label].firstMatch.tap() }
                auditButtonFrames("settings")
                app.swipeUp()
                auditButtonFrames("settings2")
                app.swipeUp()
                auditButtonFrames("settings3")
            }
            app.terminate()
        }
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        sleep(1)
        auditButtonFrames("menu")
    }
}

extension Release {
    func testPlayerThemesAndSettings() {
        for style in ["classic","reimagined"] {
            app.launchArguments=["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)","-libraryLayout",style,"-appearance","Light"]
            app.launch()
            XCUIDevice.shared.orientation = .landscapeLeft
            let song=app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Golden Hour'")).firstMatch
            XCTAssertTrue(song.waitForExistence(timeout:10))
            song.tap()
            let expand=app.buttons["ExpandPlayback"].firstMatch
            XCTAssertTrue(expand.waitForExistence(timeout:5))
            expand.tap()
            let close=app.buttons["CollapsePlayback"].firstMatch
            XCTAssertTrue(close.waitForExistence(timeout:6))
            sleep(1)
            snap(style+"Player")
            close.tap()
            app.buttons["Settings"].firstMatch.tap()
            let done=app.buttons["Done"].firstMatch
            XCTAssertTrue(done.waitForExistence(timeout:6))
            let list=app.collectionViews.firstMatch
            let support=app.buttons["Show demo"].firstMatch
            for _ in 0..<8 where !support.exists || !support.isHittable { list.swipeUp() }
            XCTAssertTrue(support.isHittable)
            let top=app.buttons["Connect your own server"].firstMatch
            for _ in 0..<8 where !top.exists || !top.isHittable { list.swipeDown() }
            XCTAssertTrue(top.isHittable)
            done.tap()
            app.terminate()
        }
    }
}

@MainActor final class SleepTimerUI:XCTestCase {
    func testScheduleAndCancelAfterRepeat() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-welcomeComplete","YES","-demoChoice","allow","-AppleLanguages","(en)"]
        app.launch()
        XCUIDevice.shared.orientation = .portrait
        app.buttons["Settings"].firstMatch.tap()
        app.staticTexts["Audio & playback"].firstMatch.tap()
        let repeatButton = app.buttons.matching(NSPredicate(format:"label BEGINSWITH 'Repeat,'")).firstMatch
        for value in ["Song","Off"] {
            repeatButton.tap()
            app.buttons[value].firstMatch.tap()
            XCTAssertTrue(app.buttons["Repeat, " + value].waitForExistence(timeout:4))
        }
        let sleep = app.buttons["Sleep timer"].firstMatch
        sleep.tap()
        let duration = app.buttons["SleepMinutes.15"].firstMatch
        XCTAssertTrue(duration.waitForExistence(timeout:5))
        duration.tap()
        XCTAssertTrue(duration.waitForNonExistence(timeout:5))
        sleep.tap()
        let cancel = app.buttons["Cancel timer"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout:5))
        cancel.tap()
        XCTAssertTrue(cancel.waitForNonExistence(timeout:5))
        sleep.tap()
        XCTAssertTrue(duration.waitForExistence(timeout:5))
        XCTAssertFalse(cancel.exists)
        app.buttons["Cancel"].firstMatch.tap()
    }
}
